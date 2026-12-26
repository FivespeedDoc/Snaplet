import AppKit

@MainActor final class RecognitionPanel: NSPanel, NSWindowDelegate, NSTextViewDelegate {
    // Cache the supported language list independently of the scanner doing
    // synchronous image analysis, so its first pass can't block the menu.
    private static let languageProvider = Recognition.Scanner()
    private let source: CGImage
    private let onCopy: (String) -> Void
    private var onClose: (() -> Void)?
    private var task: Task<Void, Never>?
    private var languageTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var initial: Recognition.Result?
    private var supported = [String]()
    private var drafts = [Recognition.Options: String]()
    private var requested: Recognition.Options?
    private var active: Recognition.Options?
    private let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.24, green: 0.83, blue: 0.74, alpha: 1)
            : NSColor(srgbRed: 0, green: 135/255, blue: 121/255, alpha: 1)
    }

    private lazy var modes = NSSegmentedControl(labels: ["", "", ""],
        trackingMode: .selectOne, target: self, action: #selector(changeRecognitionMode))
    private lazy var zoom = NSSegmentedControl(labels: ["", "", ""],
        trackingMode: .momentary, target: self, action: #selector(zoomImage(_:)))
    private let language = NSPopUpButton(frame: .zero, pullsDown: false)
    private let imageTitle = NSTextField(labelWithString: "")
    private let resultTitle = NSTextField(labelWithString: "")
    private let preview = RecognitionPreview()
    private let scroll = NSTextView.scrollableTextView()
    private var editor: NSTextView { scroll.documentView as! NSTextView }
    private let stats = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private lazy var retry = NSButton(title: "", target: self, action: #selector(retryRecognition))
    private lazy var select = NSButton(title: "", target: self, action: #selector(selectText))
    private lazy var copyAll = NSButton(title: "", target: self, action: #selector(finish))

    init(image: CGImage, initial: Recognition.Result? = nil, onCopy: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        // Start scanning while AppKit constructs the window. A quick capture
        // with a result (even empty or barcode-only) never needs a second pass.
        let firstScan = initial == nil ? Self.scan(image, using: nil) : nil
        source = image
        self.initial = initial
        self.onCopy = onCopy
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 834, height: 496),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        contentMinSize = NSSize(width: 650, height: 340)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        delegate = self
        buildView()
        localize()
        if let firstScan { recognize(nil, pending: firstScan) }
        NotificationCenter.default.addObserver(self, selector: #selector(localize(_:)), name: L10n.didChange, object: nil)
    }

    func show() {
        guard onClose != nil else { return }
        if languageTask == nil { center() }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        guard languageTask == nil else { return }
        languageTask = Task { [weak self] in
            let supported = await Self.languageProvider.languages
            guard !Task.isCancelled, let self else { return }
            self.supported = supported
            self.loadLanguages()
        }
        if let initial {
            self.initial = nil
            display(initial.options, text: initial.text)
        }
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: L10n.didChange, object: nil)
        task?.cancel()
        languageTask?.cancel()
        statsTask?.cancel()
        drafts.removeAll()
        let callback = onClose
        onClose = nil
        callback?()
    }

    private func icon(_ name: String) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        view.setAccessibilityElement(false)
        view.contentTintColor = accent
        return view
    }

    private func card(_ label: NSTextField, symbol: String, accessory: NSView, body: NSView) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.contentViewMargins = .zero
        box.fillColor = .textBackgroundColor
        box.borderColor = .separatorColor
        box.borderWidth = 0.75
        box.cornerRadius = 12
        let container = box.contentView!
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        let header = NSStackView(views: [icon(symbol), label, NSView(), accessory])
        let divider = NSBox()
        divider.boxType = .separator
        for view in [header, divider, body] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 13),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -13),
            header.topAnchor.constraint(equalTo: container.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 40),
            divider.topAnchor.constraint(equalTo: header.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            body.topAnchor.constraint(equalTo: divider.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 3),
            body.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -3),
            body.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -5)
        ])
        return box
    }

    private func buildView() {
        guard let root = contentView else { return }
        modes.selectedSegment = 0
        language.target = self
        language.action = #selector(changeRecognitionMode)
        language.widthAnchor.constraint(equalToConstant: 176).isActive = true
        let top = NSStackView(views: [modes, NSView(), icon("globe"), language])

        zoom.controlSize = .small
        preview.prepare(source)
        let left = card(imageTitle, symbol: "photo", accessory: zoom, body: preview)

        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 10, height: 14)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.allowsUndo = true
        editor.insertionPointColor = accent
        editor.delegate = self
        stats.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        stats.textColor = .secondaryLabelColor
        stats.lineBreakMode = .byTruncatingTail
        stats.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let right = card(resultTitle, symbol: "square.and.pencil", accessory: stats, body: scroll)

        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        retry.isHidden = true
        copyAll.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copyAll.imagePosition = .imageLeading
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            copyAll.bezelStyle = .glass
            copyAll.tintProminence = .primary
        }
        #endif
        copyAll.bezelColor = accent
        copyAll.keyEquivalent = "\r"
        copyAll.keyEquivalentModifierMask = .command
        let bottom = NSStackView(views: [spinner, status, NSView(), retry, select, copyAll])
        for view in [top, left, right, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            left.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            left.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 15),
            right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 12),
            right.topAnchor.constraint(equalTo: left.topAnchor),
            right.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            right.widthAnchor.constraint(equalTo: left.widthAnchor, multiplier: 1.16),
            right.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            bottom.topAnchor.constraint(equalTo: right.bottomAnchor, constant: 15),
            bottom.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
    }

    @objc private func zoomImage(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 0: preview.magnification = max(1, preview.magnification / 1.6)
        case 1: preview.magnification = 1
        case 2: preview.magnification = min(preview.maxMagnification, preview.magnification * 1.6)
        default: break
        }
    }

    @objc private func localize(_ notification: Notification? = nil) {
        title = L("识别与校对", "Review Text and Codes")
        modes.setAccessibilityLabel(L("识别模式", "Recognition mode"))
        modes.setLabel(L("普通文字", "Plain Text"), forSegment: 0)
        modes.setLabel(L("保留缩进", "Keep Indentation"), forSegment: 1)
        modes.setLabel(L("二维码与条形码", "QR & Barcodes"), forSegment: 2)
        modes.setToolTip(L("按等宽字体估算缩进，关闭拼写纠正", "Estimate indentation for monospaced text and disable spelling correction."), forSegment: 1)
        modes.setToolTip(L("读取二维码和条形码的文字，不自动打开链接", "Read QR codes and barcodes without opening links."), forSegment: 2)
        language.setAccessibilityLabel(L("识别语言", "Recognition language"))
        loadLanguages()
        let zoomItems = [("minus.magnifyingglass", L("缩小", "Zoom Out")),
                         ("arrow.down.right.and.arrow.up.left", L("适应窗口", "Fit to Window")),
                         ("plus.magnifyingglass", L("放大", "Zoom In"))]
        for (index, (symbol, label)) in zoomItems.enumerated() {
            zoom.setToolTip(label, forSegment: index)
            zoom.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: label), forSegment: index)
        }
        imageTitle.stringValue = L("原图", "Original")
        resultTitle.stringValue = L("识别结果", "Result")
        preview.documentView?.setAccessibilityLabel(L("待识别的原图", "Original image for recognition"))
        editor.setAccessibilityLabel(L("可编辑的识别结果", "Editable recognition result"))
        retry.title = L("重试", "Retry")
        select.title = L("全选", "Select All")
        copyAll.title = L("复制全部", "Copy All")
        copyAll.toolTip = L("复制全部并关闭窗口（⌘↩）", "Copy all and close the window (⌘↩)")
        if active != nil {
            updateStats()
        } else {
            status.stringValue = retry.isHidden ? progressMessage : failureMessage
        }
    }

    private var progressMessage: String { L("正在本机识别…", "Recognizing on this Mac…") }
    private var failureMessage: String { L("识别失败，请重试或切换模式。", "Recognition failed. Retry or switch modes.") }

    private func loadLanguages() {
        let selected = language.selectedItem?.representedObject as? String ?? active?.language ?? requested?.language
        language.removeAllItems()
        language.addItem(withTitle: L("自动检测语言", "Auto-Detect"))
        let names = ["zh-Hans": L("简体中文", "Simplified Chinese"), "zh-Hant": L("繁体中文", "Traditional Chinese"),
                     "ja-JP": L("日语", "Japanese"), "en-US": L("英语", "English"), "ko-KR": L("韩语", "Korean")]
        let locale = L10n.locale
        for code in supported {
            let name = names[code] ?? locale.localizedString(forIdentifier: code) ?? code
            // NSPopUpButton replaces an item if a second locale has the same title.
            language.addItem(withTitle: language.item(withTitle: name) == nil ? name : "\(name) (\(code))")
            language.lastItem?.representedObject = code
        }
        if let selected, let item = language.itemArray.first(where: { $0.representedObject as? String == selected }) {
            language.select(item)
        }
        updateLanguageHelp()
    }

    private func updateLanguageHelp() {
        language.toolTip = language.indexOfSelectedItem == 0
            ? L("自动检测语言，优先识别中文和英文", "Auto-detect the language, prioritizing Chinese and English.")
            : language.titleOfSelectedItem
    }

    @objc private func changeRecognitionMode() {
        updateLanguageHelp()
        let mode = Recognition.Mode(rawValue: modes.selectedSegment) ?? .text
        let code = mode == .barcode ? nil : language.selectedItem?.representedObject as? String
        let options = Recognition.Options(mode: mode, language: code)
        guard options != active else { return }
        if let active { drafts[active] = editor.string }
        recognize(options)
    }

    @objc private func retryRecognition() { recognize(requested) }

    private static func scan(_ image: CGImage, using options: Recognition.Options?) -> Task<Recognition.Result, Error> {
        Task.detached(priority: .userInitiated) {
            try await Recognition.scanner.read(image, using: options)
        }
    }

    private func recognize(_ options: Recognition.Options?, pending: Task<Recognition.Result, Error>? = nil) {
        task?.cancel()
        statsTask?.cancel()
        requested = options
        active = nil
        editor.string = ""
        editor.undoManager?.removeAllActions()
        editor.isEditable = false
        retry.isHidden = true
        select.isEnabled = false
        copyAll.isEnabled = false
        stats.stringValue = ""
        stats.toolTip = nil
        status.toolTip = nil
        language.isEnabled = options?.mode != .barcode
        if let options, let saved = drafts[options] {
            display(options, text: saved)
            return
        }
        spinner.startAnimation(nil)
        status.stringValue = progressMessage
        let scan = pending ?? Self.scan(source, using: options)
        task = Task { [weak self] in
            do {
                let result = try await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: {
                    scan.cancel()
                }
                guard !Task.isCancelled else { return }
                self?.display(result.options, text: result.text)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.spinner.stopAnimation(nil)
                self.status.stringValue = self.failureMessage
                self.status.toolTip = error.localizedDescription
                self.retry.isHidden = false
            }
        }
    }

    private func display(_ options: Recognition.Options, text: String) {
        spinner.stopAnimation(nil)
        active = options
        modes.selectedSegment = options.mode.rawValue
        language.isEnabled = options.mode != .barcode
        let code = options.mode == .code
        scroll.hasHorizontalScroller = code
        editor.isHorizontallyResizable = code
        editor.textContainer?.widthTracksTextView = !code
        editor.textContainer?.containerSize = NSSize(width: code ? .greatestFiniteMagnitude : max(1, scroll.contentSize.width - 20),
                                                     height: .greatestFiniteMagnitude)
        editor.setFrameSize(NSSize(width: scroll.contentSize.width, height: scroll.contentSize.height))
        editor.font = code ? .monospacedSystemFont(ofSize: 14, weight: .regular) : .systemFont(ofSize: 16)
        editor.string = text
        editor.isEditable = true
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        makeFirstResponder(editor)
        updateStats()
    }

    func textDidChange(_ notification: Notification) { updateStats(editing: true) }

    private func updateStats(editing: Bool = false) {
        let length = editor.textStorage?.length ?? editor.string.utf16.count
        select.isEnabled = length > 0
        copyAll.isEnabled = length > 0
        if length == 0 {
            status.stringValue = active?.mode == .barcode
                ? L("未找到可读取的二维码或条形码", "No readable QR codes or barcodes found.")
                : L("未找到文字，可试试切换识别语言。", "No text found. Try another language.")
        } else {
            switch active?.mode {
            case .barcode: status.stringValue = L("仅显示码内文字，链接不会自动打开。", "Decoded text only. Links stay closed.")
            case .code: status.stringValue = L("已按等宽字体估算缩进，可直接修改。", "Indentation is estimated. Edit as needed.")
            default: status.stringValue = L("在本机识别 · 可编辑或按 ⌘C 复制选区", "On-device OCR · Edit or press ⌘C to copy a selection")
            }
        }
        status.toolTip = status.stringValue
        statsTask?.cancel()
        // Avoid traversing a long document on every keystroke. Copy and Select
        // All still reflect the current editor contents immediately.
        if editing && length > 8192 {
            statsTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                self?.showCounts()
            }
        } else {
            showCounts()
        }
    }

    private func showCounts() {
        let (lines, characters) = Recognition.statistics(editor.string)
        let lineUnit = lines == 1 ? "line" : "lines"
        let characterUnit = characters == 1 ? "character" : "characters"
        stats.stringValue = L("\(lines) 行 · \(characters) 字", "\(lines) \(lineUnit) · \(characters) \(characterUnit)")
        stats.toolTip = stats.stringValue
    }

    @objc private func selectText() {
        makeFirstResponder(editor)
        editor.selectAll(nil)
    }

    @objc private func finish() {
        guard !editor.string.isEmpty else { return }
        onCopy(editor.string)
        close()
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if flags == .command, key == "w" { close(); return true }
        if editor.isEditable, flags == .command {
            switch key {
            case "a": selectText()
            case "c": editor.copy(nil)
            case "x": editor.cut(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "z": editor.undoManager?.undo()
            case "\r": finish()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        if flags == [.command, .shift], key == "z" { editor.undoManager?.redo(); return true }
        return super.performKeyEquivalent(with: event)
    }
}

private final class RecognitionPreview: NSScrollView {
    func prepare(_ image: CGImage) {
        let view = NSImageView(image: NSImage(cgImage: image, size: .zero))
        view.imageScaling = .scaleProportionallyUpOrDown
        documentView = view
        drawsBackground = false
        scrollerStyle = .overlay
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 1
        maxMagnification = 24
    }

    override func layout() {
        super.layout()
        if documentView?.frame.size != contentView.frame.size {
            documentView?.setFrameSize(contentView.frame.size)
        }
    }
}
