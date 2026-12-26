import AppKit
import UniformTypeIdentifiers

@MainActor
private final class EditorWindow: NSWindow {
    var shortcut: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class EditorToolButton: NSButton {
    private var tracking: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }
    var selected = false {
        didSet {
            guard oldValue != selected else { return }
            contentTintColor = selected ? Self.mint : .labelColor
            setAccessibilityValue(selected ? 1 : 0)
            needsDisplay = true
        }
    }
    private static let mint = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.32, green: 0.88, blue: 0.79, alpha: 1)
        }
        return NSColor(srgbRed: 0, green: 0.53, blue: 0.475, alpha: 1)
    }

    override var alignmentRectInsets: NSEdgeInsets { .init() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if selected || (hovered && isEnabled) {
            let color = selected ? Self.mint.withAlphaComponent(0.15) : NSColor.labelColor.withAlphaComponent(0.065)
            color.setFill()
            let radius = min(bounds.width, bounds.height) / 2
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            shape.fill()
            if selected && NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                NSColor.labelColor.setStroke()
                shape.stroke()
            }
        }
        super.draw(dirtyRect)
    }
}

/// Keep the controls and their selection intact when display settings change.
@MainActor
private final class EditorToolbar: NSView {
    private let controls: NSStackView

    init(_ controls: NSStackView) {
        self.controls = controls
        super.init(frame: .zero)
        showPlainControls()
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(updateMaterial), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            updateMaterial()
        }
        #endif
    }

    required init?(coder: NSCoder) { nil }

    private func showPlainControls() {
        // NSGlassEffectView manages layout while it owns the stack.
        controls.translatesAutoresizingMaskIntoConstraints = true
        controls.autoresizingMask = [.width, .height]
        controls.frame = bounds
        addSubview(controls)
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    @objc private func updateMaterial() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            guard let glass = subviews.first as? NSGlassEffectView else { return }
            glass.contentView = nil
            glass.removeFromSuperview()
            showPlainControls()
        } else if controls.superview === self {
            let glass = NSGlassEffectView(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.cornerRadius = 20
            glass.contentView = controls
            addSubview(glass)
        }
    }
    #endif
}

enum EditorCloseDecision {
    case saveProject, discard, cancel

    static func mayClose(changed: Bool, ask: () -> Self, save: () -> Bool) -> Bool {
        guard changed else { return true }
        switch ask() {
        case .saveProject: return save()
        case .discard: return true
        case .cancel: return false
        }
    }
}

@MainActor
final class EditorController: NSObject, NSWindowDelegate {
    private let window: EditorWindow
    private let canvas: EditorCanvas
    private let onCopy, onPin: (CGImage) -> Void
    private let onSave: (CGImage) -> Bool
    private var closed = false
    private var presentingDialog = false
    private var projectName: String? { didSet { updateTitle() } }
    private var localizations: [() -> Void] = []
    private let onClose: () -> Void
    var onRecognize: ((CGImage) -> Void)? {
        didSet { recognizeButton.isHidden = onRecognize == nil }
    }
    var onCutout: ((CGImage) -> Void)? {
        didSet { cutoutButton.isHidden = onCutout == nil }
    }

    private var tools: [EditorToolButton] = []
    private let undoButton = EditorToolButton()
    private let redoButton = EditorToolButton()
    private let recognizeButton = EditorToolButton()
    private let cutoutButton = EditorToolButton()
    private let colorButton = EditorToolButton()
    private let widthButton = EditorToolButton()
    private let backgroundButton = EditorToolButton()
    private let zoomButton = EditorToolButton()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let weights: [CGFloat] = [2, 4, 7, 11]
    private let palette: [(() -> String, NSColor)] = [
        ({ L("朱红", "Vermilion") }, NSColor(srgbRed: 0.98, green: 0.26, blue: 0.22, alpha: 1)),
        ({ L("橙色", "Orange") }, NSColor(srgbRed: 1, green: 0.54, blue: 0.08, alpha: 1)),
        ({ L("明黄", "Bright Yellow") }, NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1)),
        ({ L("青绿", "Teal") }, NSColor(srgbRed: 0, green: 0.68, blue: 0.55, alpha: 1)),
        ({ L("蓝色", "Blue") }, NSColor(srgbRed: 0.05, green: 0.48, blue: 1, alpha: 1)),
        ({ L("紫色", "Purple") }, NSColor(srgbRed: 0.60, green: 0.30, blue: 0.92, alpha: 1)),
        ({ L("白色", "White") }, .white), ({ L("黑色", "Black") }, .black)
    ]
    private var normalInk = 0
    private var highlightInk = 2
    private var colorIndex: Int { canvas.tool == .highlight ? highlightInk : normalInk }
    private var displayedColor: Int?

    init(image: CGImage, onCopy: @escaping (CGImage) -> Void, onSave: @escaping (CGImage) -> Bool,
         onPin: @escaping (CGImage) -> Void, onClose: @escaping () -> Void) {
        self.onCopy = onCopy
        self.onSave = onSave
        self.onPin = onPin
        self.onClose = onClose
        canvas = EditorCanvas(image: image)
        let screen = NSScreen.main
        let available = screen?.visibleFrame.size ?? CGSize(width: 1280, height: 850)
        let backing = screen?.backingScaleFactor ?? 2
        let width = min(max(840, CGFloat(image.width) / backing + 54), 1200, available.width * 0.92)
        let height = min(max(510, CGFloat(image.height) / backing + 170), 920, available.height * 0.86)
        window = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        updateTitle()
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.contentMinSize = CGSize(width: 730, height: 330)
        window.shortcut = { [weak self] in self?.handleShortcut($0) ?? false }
        buildInterface()
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange(_:)), name: L10n.didChange, object: nil)
        canvas.onChange = { [weak self] in self?.refresh() }
        refresh()
        window.center()
    }

    private func updateTitle() {
        window.title = "Snaplet · " + (projectName ?? L("标注", "Annotate"))
    }

    // Refresh in place so switching languages preserves the draft and viewport.
    @objc private func languageDidChange(_ notification: Notification) {
        updateTitle()
        for localize in localizations { localize() }
        canvas.refreshLanguage()
        refresh()
    }

    private static var projectType: UTType {
        UTType(filenameExtension: "snaplet", conformingTo: .data) ?? .data
    }

    static func openProject(onCopy: @escaping (CGImage) -> Void, onSave: @escaping (CGImage) -> Bool,
                            onPin: @escaping (CGImage) -> Void, onClose: @escaping () -> Void) throws -> EditorController? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [projectType]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L("打开 Snaplet 标注项目，继续编辑原始截图。", "Open a Snaplet project to continue editing the original screenshot.")
        panel.prompt = L("打开项目", "Open Project")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try loadProject(at: url, onCopy: onCopy, onSave: onSave, onPin: onPin, onClose: onClose)
    }

    static func loadProject(at url: URL, onCopy: @escaping (CGImage) -> Void, onSave: @escaping (CGImage) -> Bool,
                            onPin: @escaping (CGImage) -> Void, onClose: @escaping () -> Void) throws -> EditorController {
        let document = try EditorProject.read(from: url)
        let editor = EditorController(image: document.image, onCopy: onCopy, onSave: onSave, onPin: onPin, onClose: onClose)
        editor.canvas.restore(document)
        editor.projectName = url.lastPathComponent
        return editor
    }

    @objc private func saveProject() {
        guard !presentingDialog else { return }
        presentingDialog = true
        defer { presentingDialog = false }
        _ = writeProject()
    }

    private func writeProject() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.projectType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.message = L("项目包含完整原图，任何人都可恢复被遮挡、打码或裁剪的内容。分享前请用「保存…」导出图片。",
                          "Projects include the full original image. Anyone with the file can recover redacted, " +
                          "pixelated, or cropped content. Use “Save…” to export an image for sharing.")
        panel.prompt = L("保存项目", "Save Project")
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "Snaplet " + date.string(from: Date()) + ".snaplet"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        canvas.commitEdits()
        do {
            try EditorProject.encode(canvas.document).write(to: url, options: .atomic)
            canvas.markSaved()
            projectName = url.lastPathComponent
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        window.contentView?.layoutSubtreeIfNeeded()
        canvas.updateLayout(force: true, reset: true)
        NSApp.activate()
    }

    func close() { _ = requestClose() }

    /// Synchronous so applicationShouldTerminate can stop on a cancelled save.
    func requestClose() -> Bool {
        if closed { return true }
        guard windowShouldClose(window) else { return false }
        window.close()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !presentingDialog, sender.attachedSheet == nil else { return false }
        presentingDialog = true
        defer { presentingDialog = false }
        return EditorCloseDecision.mayClose(changed: canvas.hasUnsavedChanges, ask: askBeforeClosing, save: writeProject)
    }

    private func askBeforeClosing() -> EditorCloseDecision {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = L("要保存未完成的标注吗？", "Save your annotations?")
        alert.informativeText = L("保存项目可保留标注和完整原图，包括已遮挡或裁剪的内容。若只想导出图片，请取消后按 ⌘S。",
                                  "A project keeps your annotations and the full original image, including redacted " +
                                  "or cropped content. To export just the image, click Cancel and press ⌘S.")
        alert.addButton(withTitle: L("保存项目…", "Save Project…"))
        alert.addButton(withTitle: L("取消", "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("放弃更改", "Discard Changes")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .saveProject
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        NotificationCenter.default.removeObserver(self, name: L10n.didChange, object: nil)
        window.delegate = nil
        onClose()
    }

    private func buildInterface() {
        guard let root = window.contentView else { return }
        let scroll = EditorScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = canvas

        tools = EditorTool.allCases.map { tool in
            let button = icon(tool.symbol, "\(tool.title)  \(tool.key.uppercased())", #selector(pickTool(_:)))
            button.tag = tool.rawValue
            return button
        }
        icon("circle.fill", L("标注颜色", "Annotation Color"), #selector(openColors(_:)), colorButton)
        icon("lineweight", L("粗细与字号", "Line Width and Text Size"), #selector(openWidths(_:)), widthButton)
        icon("rectangle.inset.filled", L("背景与圆角", "Background and Corners"), #selector(openBackgrounds(_:)),
             backgroundButton, title: L("背景", "Frame"))
        icon("arrow.uturn.backward", L("撤销  ⌘Z", "Undo  ⌘Z"), #selector(undo), undoButton)
        icon("arrow.uturn.forward", L("重做  ⇧⌘Z", "Redo  ⇧⌘Z"), #selector(redo), redoButton)
        icon("text.viewfinder", L("提取文字与扫码", "Extract Text & Scan Codes"), #selector(recognize),
             recognizeButton, title: L("识别", "Scan"))
        recognizeButton.isHidden = onRecognize == nil
        icon("person.and.background.dotted", L("从当前图片中抠出主体", "Remove the Background from the Edited Image"),
             #selector(cutout), cutoutButton, title: L("抠图", "Cutout"), size: 72)
        if cutoutButton.image == nil { cutoutButton.image = symbol("person.crop.rectangle", size: 13) }
        cutoutButton.isHidden = onCutout == nil
        let project = icon("doc.badge.plus", L("保存可编辑项目…  ⇧⌘S", "Save Editable Project…  ⇧⌘S"),
                           #selector(saveProject), title: L("项目", "Project"), size: 72)
        var topItems: [NSView] = tools
        topItems += [separator(), colorButton, widthButton, backgroundButton, separator(), project, recognizeButton, cutoutButton,
                     separator(), undoButton, redoButton]
        let controls = row(topItems, spacing: 1)
        controls.distribution = .equalSpacing
        controls.edgeInsets = .init(top: 0, left: 6, bottom: 0, right: 6)
        let header = EditorToolbar(controls)

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sizeLabel.textColor = .secondaryLabelColor
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.usesSingleLineMode = false
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 2
        hintLabel.alignment = .center
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hintLabel.setContentHuggingPriority(.init(1), for: .horizontal)

        let minus = icon("minus", L("缩小  ⌘−", "Zoom Out  ⌘−"), #selector(zoomOut), size: 25)
        let plus = icon("plus", L("放大  ⌘+", "Zoom In  ⌘+"), #selector(zoomIn), size: 25)
        icon("chevron.down", L("缩放比例", "Zoom"), #selector(openZoom(_:)), zoomButton, title: "100%", size: 66)
        zoomButton.imagePosition = .imageTrailing
        zoomButton.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoomButton.image = symbol("chevron.down", size: 9)
        let zoom = row([minus, zoomButton, plus], spacing: 1)
        let pin = action(L("置顶", "Pin"), "pin", #selector(pin))
        let save = action(L("保存…", "Save…"), "square.and.arrow.down", #selector(save),
                          help: L("保存图片  ⌘S", "Save Image  ⌘S"))
        let copy = action(L("复制", "Copy"), "doc.on.doc", #selector(copyImage),
                          help: L("复制并关闭  ⌘C", "Copy and Close  ⌘C"))
        copy.bezelColor = NSColor(srgbRed: 0, green: 0.53, blue: 0.475, alpha: 1)
        let footer = row([sizeLabel, separator(), zoom, hintLabel, pin, save, copy], spacing: 10)

        for view in [header, scroll, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let preferredWidth = header.widthAnchor.constraint(equalToConstant: 776)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 2),
            header.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            header.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -24),
            preferredWidth,
            header.heightAnchor.constraint(equalToConstant: 40),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 56)
        ])
    }

    private func row(_ items: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: items)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = spacing
        return stack
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return line
    }

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    private func localize(_ update: @escaping () -> Void) {
        update()
        localizations.append(update)
    }

    @discardableResult
    private func icon(_ name: String, _ label: @autoclosure @escaping () -> String, _ selector: Selector,
                      _ existing: EditorToolButton? = nil, title: @autoclosure @escaping () -> String = "",
                      size: CGFloat = 30) -> EditorToolButton {
        let button = existing ?? EditorToolButton()
        button.setButtonType(.momentaryChange)
        button.isBordered = false
        localize {
            let help = label()
            button.title = title()
            button.toolTip = help
            button.setAccessibilityLabel(help)
        }
        button.image = symbol(name, size: button.title.isEmpty ? 15 : 13)
        button.imagePosition = button.title.isEmpty ? .imageOnly : .imageLeading
        button.contentTintColor = .labelColor
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.target = self
        button.action = selector
        button.widthAnchor.constraint(equalToConstant: button.title.isEmpty ? size : max(66, size)).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return button
    }

    private func action(_ title: @autoclosure @escaping () -> String, _ icon: String, _ selector: Selector,
                        help: @autoclosure @escaping () -> String? = nil) -> NSButton {
        let button = NSButton(title: "", target: self, action: selector)
        localize {
            button.title = title()
            button.toolTip = help()
        }
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.image = symbol(icon, size: 13)
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 13, weight: .medium)
        return button
    }

    private func refresh() {
        window.isDocumentEdited = canvas.hasUnsavedChanges
        for button in tools { button.selected = button.tag == canvas.tool.rawValue }
        undoButton.isEnabled = canvas.document.canUndo
        redoButton.isEnabled = canvas.document.canRedo
        backgroundButton.selected = canvas.document.frame.background != .none
        colorButton.isEnabled = canvas.tool.usesColor
        widthButton.isEnabled = canvas.tool.usesWidth
        if displayedColor != colorIndex {
            displayedColor = colorIndex
            canvas.ink = palette[colorIndex].1
            colorButton.image = swatch([canvas.ink.cgColor])
        }
        let size = canvas.document.outputRect.size
        let dimensions = "\(Int(size.width)) × \(Int(size.height)) px"
        let zoom = "\(Int((canvas.ratio * 100).rounded()))%"
        let hint = canvas.hint
        if sizeLabel.stringValue != dimensions { sizeLabel.stringValue = dimensions }
        if zoomButton.title != zoom { zoomButton.title = zoom }
        if hintLabel.stringValue != hint {
            hintLabel.stringValue = hint
            hintLabel.toolTip = hint
        }
    }

    private func swatch(_ colors: [CGColor]) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext, let first = colors.first else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            let circle = rect.insetBy(dx: 1, dy: 1)
            context.addEllipse(in: circle)
            context.clip()
            if colors.count > 1, let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                                          colors: colors as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 18, y: 18), options: [])
            } else {
                context.setFillColor(first)
                context.fill(circle)
            }
            context.setStrokeColor(NSColor.separatorColor.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: circle)
            return true
        }
    }

    @objc private func pickTool(_ sender: NSButton) {
        if let tool = EditorTool(rawValue: sender.tag) { canvas.selectTool(tool) }
    }

    private func item(_ title: String, _ action: Selector, tag: Int, checked: Bool, colors: [CGColor] = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.tag = tag
        item.state = checked ? .on : .off
        if !colors.isEmpty { item.image = swatch(colors) }
        return item
    }

    private func present(_ menu: NSMenu, from button: NSButton) {
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    @objc private func openColors(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, entry) in palette.enumerated() {
            menu.addItem(item(entry.0(), #selector(setColor(_:)), tag: index, checked: index == colorIndex, colors: [entry.1.cgColor]))
        }
        present(menu, from: sender)
    }

    @objc private func setColor(_ sender: NSMenuItem) {
        canvas.finishText()
        if canvas.tool == .highlight { highlightInk = sender.tag } else { normalInk = sender.tag }
        refresh()
    }

    @objc private func openWidths(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, name) in [L("精细", "Fine"), L("常规", "Regular"), L("粗", "Thick"), L("特粗", "Extra Thick")].enumerated() {
            menu.addItem(item(name, #selector(setWidth(_:)), tag: index, checked: weights[index] == canvas.lineWidth))
        }
        present(menu, from: sender)
    }

    @objc private func setWidth(_ sender: NSMenuItem) {
        canvas.finishText()
        canvas.lineWidth = weights[sender.tag]
    }

    @objc private func openBackgrounds(_ sender: NSButton) {
        let style = canvas.document.frame
        let menu = NSMenu()
        for field in EditorBackground.allCases {
            menu.addItem(item(field.name, #selector(setBackground(_:)), tag: field.rawValue,
                              checked: style.background == field, colors: field.colors))
        }
        menu.addItem(.separator())
        let padding = NSMenu()
        for value in [3, 6, 10, 16] {
            padding.addItem(item("\(value)%", #selector(setPadding(_:)), tag: value, checked: style.padding == CGFloat(value) / 100))
        }
        menu.addItem(withTitle: L("边距", "Padding"), action: nil, keyEquivalent: "").submenu = padding
        let radius = NSMenu()
        for (index, name) in [L("直角", "Square"), L("小圆角", "Slightly Rounded"), L("大圆角", "Rounded")].enumerated() {
            let value = [0, 22, 50][index]
            radius.addItem(item(name, #selector(setRadius(_:)), tag: value, checked: style.radius == CGFloat(value) / 1000))
        }
        menu.addItem(withTitle: L("圆角", "Corners"), action: nil, keyEquivalent: "").submenu = radius
        present(menu, from: sender)
    }

    @objc private func setBackground(_ sender: NSMenuItem) {
        var frame = canvas.document.frame
        frame.background = EditorBackground(rawValue: sender.tag) ?? .none
        canvas.updateFrame(frame)
    }

    @objc private func setPadding(_ sender: NSMenuItem) {
        var frame = canvas.document.frame
        frame.padding = CGFloat(sender.tag) / 100
        if frame.background == .none { frame.background = .mint }
        canvas.updateFrame(frame)
    }

    @objc private func setRadius(_ sender: NSMenuItem) {
        var frame = canvas.document.frame
        frame.radius = CGFloat(sender.tag) / 1000
        if frame.background == .none { frame.background = .mint }
        canvas.updateFrame(frame)
    }

    private var zoomOptions: [(String, EditorZoom)] {
        [
            (L("适合窗口      ⌘0", "Fit to Window      ⌘0"), .fit), (L("适合宽度      ⌘2", "Fit Width      ⌘2"), .fitWidth),
            (L("适合高度      ⌘3", "Fit Height      ⌘3"), .fitHeight), (L("实际像素      ⌘1", "Actual Pixels      ⌘1"), .actual(1)),
            ("25%", .actual(0.25)), ("50%", .actual(0.5)), ("150%", .actual(1.5)),
            ("200%", .actual(2)), ("400%", .actual(4)), ("800%", .actual(8))
        ]
    }

    @objc private func openZoom(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, option) in zoomOptions.enumerated() {
            if index == 4 { menu.addItem(.separator()) }
            menu.addItem(item(option.0, #selector(setZoom(_:)), tag: index, checked: canvas.zoom == option.1))
        }
        present(menu, from: sender)
    }

    @objc private func setZoom(_ sender: NSMenuItem) { canvas.setZoom(zoomOptions[sender.tag].1) }
    @objc private func zoomIn() { canvas.magnify(by: 1.25) }
    @objc private func zoomOut() { canvas.magnify(by: 0.8) }
    @objc private func undo() { canvas.stepHistory(redo: false) }
    @objc private func redo() { canvas.stepHistory(redo: true) }
    @objc private func save() {
        guard !presentingDialog else { return }
        presentingDialog = true
        defer { presentingDialog = false }
        export { image in
            if self.onSave(image) { self.canvas.markSaved() }
        }
    }
    @objc private func copyImage() { export(onCopy, closeAfter: true) }
    @objc private func pin() { export(onPin, closeAfter: true) }
    @objc private func recognize() { if let onRecognize { export(onRecognize) } }
    @objc private func cutout() { if let onCutout { export(onCutout) } }

    private func export(_ action: (CGImage) -> Void, closeAfter: Bool = false) {
        canvas.commitEdits()
        guard let image = canvas.document.renderedImage() else {
            let alert = NSAlert()
            alert.messageText = L("无法导出图片", "Couldn’t Export Image")
            alert.informativeText = L("图片可能过大，请裁剪后再试。", "The image may be too large. Crop it and try again.")
            alert.beginSheetModal(for: window)
            return
        }
        action(image)
        if closeAfter { window.close() }
    }

    private func handleShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        guard flags == .command || flags == [.shift, .command],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let shift = flags.contains(.shift)
        if shift && key == "s" { saveProject(); return true }
        guard !shift || ["z", "=", "+"].contains(key) else { return false }
        if let editor = window.firstResponder as? NSTextView {
            switch key {
            case "a": editor.selectAll(nil)
            case "x": editor.cut(nil)
            case "c": editor.copy(nil)
            case "v": editor.pasteAsPlainText(nil)
            case "z": if shift { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
            case "s": save()
            case "w": close()
            default: return false
            }
            return true
        }
        switch key {
        case "z": if shift { redo() } else { undo() }
        case "c": copyImage()
        case "s": save()
        case "w": close()
        case "0": canvas.setZoom(.fit)
        case "1": canvas.setZoom(.actual(1))
        case "2": canvas.setZoom(.fitWidth)
        case "3": canvas.setZoom(.fitHeight)
        case "=", "+": zoomIn()
        case "-": zoomOut()
        default: return false
        }
        return true
    }
}
