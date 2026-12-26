import SwiftUI
import UniformTypeIdentifiers

extension SnapApp {
    private func clipboard() -> NSPasteboard {
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with:preferences.bool(forKey:"localClipboard") ? [.currentHostOnly] : [])
        return pb
    }
    func copyText(_ value:String,caption:String = L("文字已复制","Text copied"),screen:NSScreen? = nil) {
        guard !value.isEmpty else { return }
        if clipboard().setString(value,forType:.string) { notice(caption,screen:screen) }
        else { problem(SnapError(L("无法写入剪贴板。","Couldn’t write to the clipboard."))) }
    }
    @discardableResult func copyPNG(_ png:Data,quiet:Bool = false) -> Bool {
        let ok = clipboard().setData(png,forType:.png)
        if !ok { problem(SnapError(L("无法复制图片，请重试。","Couldn’t copy the image. Please try again."))) }
        else if !quiet { notice(L("图片已复制","Image copied")) }
        return ok
    }
    func copyImage(_ image:CGImage) {
        attempt { copyPNG(try Images.data(image)) }
    }
    func extract(_ image:CGImage,screen:NSScreen?) {
        let id = operation, pasteID = NSPasteboard.general.changeCount
        recognitionTask?.cancel()
        recognitionTask = Task {
            let progress = Task {
                try await Task.sleep(for:.milliseconds(150))
                guard id == operation, !Task.isCancelled else { return }
                notice(L("识别中…","Recognizing…"),icon:"text.viewfinder",screen:screen)
            }
            defer {
                progress.cancel()
                if id == operation { recognitionTask = nil }
            }
            do {
                let result = try await Recognition.scanner.read(image)
                let text = result.text
                guard id == operation else { return }
                flash.hide()
                guard !text.isEmpty && pasteID == NSPasteboard.general.changeCount else {
                    review(image,initial:result); return
                }
                let count = text.count
                copyText(text,caption:L("已复制 \(count) 个字符",count == 1 ? "Copied 1 character" : "Copied \(count) characters"),screen:screen)
            } catch {
                if !Task.isCancelled && id == operation { flash.hide(); review(image) }
            }
        }
    }
    @discardableResult private func copy(_ shot:Shot,png:Data,quiet:Bool) -> Bool {
        guard shot.isHDR else { return copyPNG(png,quiet:quiet) }
        let item = NSPasteboardItem()
        let ok = item.setData(shot.original,forType:NSPasteboard.PasteboardType(UTType.heic.identifier))
            && item.setData(png,forType:.png) && clipboard().writeObjects([item])
        if !ok { problem(SnapError(L("无法复制截图。","Couldn’t copy the capture."))) }
        else if !quiet { notice(L("HDR 截图已复制","HDR capture copied")) }
        return ok
    }
    func copyShot(_ shot:Shot) {
        guard shot.isHDR else { copyPNG(shot.original); return }
        let change = NSPasteboard.general.changeCount
        Task {
            do {
                let png = try await Task.detached(priority:.userInitiated) { try shot.compatiblePNG() }.value
                if NSPasteboard.general.changeCount == change { copy(shot,png:png,quiet:false) }
            } catch { problem(error) }
        }
    }
    func pinCapture(_ image:CGImage, screen:NSScreen?) {
        guard image.bitsPerComponent > 8 else { pin(image,screen:screen); return }
        let id = operation
        Task {
            do {
                let prepared = try await Task.detached(priority:.userInitiated) { try StillImage(image) }.value
                guard operation == id else { return }
                pin(prepared.base,screen:screen,source:prepared.hdrShot)
                if prepared.hdrFailed { hdrWarning(screen:screen) }
            } catch { problem(error) }
        }
    }
    private func hdrWarning(screen:NSScreen?) {
        notice(L("HDR 编码失败，已保留普通截图。","HDR encoding failed. Kept an SDR image."),
               icon:"exclamationmark.triangle",screen:screen)
    }
    func receive(_ image:CGImage,screen:NSScreen?) {
        let after = preferences.string(forKey:"after") ?? "copy"
        let auto = preferences.bool(forKey:"autosave")
        let format = Format.preferred
        let showPreview = after == "preview" || (after == "copy" && preferences.bool(forKey:"preview"))
        let id = operation, change = NSPasteboard.general.changeCount
        let direct = after == "edit" || after == "pin"
        let needsShot = !direct || history.days >= 0
        let isWide = image.bitsPerComponent > 8
        if !isWide && direct {
            if after == "edit" { edit(image) } else { pin(image,screen:screen) }
            if !needsShot && !auto { return }
        }
        Task {
            do {
                let (prepared,shot,png) = try await Task.detached(priority:.userInitiated) {
                    let prepared = try StillImage(image)
                    let shot = needsShot ? try prepared.shot() : (after == "pin" ? prepared.hdrShot : nil)
                    // Reuse the decoded preview for the SDR clipboard fallback.
                    let png = after == "copy" ? (prepared.heic == nil ? shot?.original : try Images.data(prepared.base)) : nil
                    return (prepared,shot,png)
                }.value
                if id == operation {
                    if direct && isWide {
                        if after == "edit" { edit(prepared.base) }
                        else { pin(prepared.base,screen:screen,source:shot?.isHDR == true ? shot : nil) }
                    } else if let shot, !direct {
                        let copied = png.map { change == NSPasteboard.general.changeCount && copy(shot,png:$0,quiet:true) } ?? false
                        if showPreview || (after == "copy" && !copied) {
                            showPreviewCard(shot,copied:copied,screen:screen)
                        } else if copied { notice(L("图片已复制","Image copied"),screen:screen) }
                    }
                    if prepared.hdrFailed { hdrWarning(screen:screen) }
                }
                if needsShot, let shot { attempt { try history.add(shot) } }
                if auto {
                    try await Task.detached(priority:.utility) {
                        if let original = prepared.heic { try Images.autosave(original,format:.heic) }
                        else if format == .png, let shot { try Images.autosave(shot.original,format:.png) }
                        else { try Images.autosave(Images.data(prepared.base,format:format),format:format) }
                    }.value
                }
            } catch { problem(error) }
        }
    }
    func restore(_ shot: Shot) {
        dismiss(); showPreviewCard(shot,copied:false,screen:targetScreen)
    }
    private func showPreviewCard(_ shot:Shot,copied:Bool,screen:NSScreen?) {
        quick.present(PreviewCard(app:self,shot:shot,copied:copied),at:screen ?? targetScreen,
                      duration:preferences.integer(forKey:"previewSeconds"))
    }
    enum ImageAction {
        case pin, edit, review, cutout
    }
    private func useImage(_ image:CGImage, for action:ImageAction) {
        switch action {
        case .pin: pin(image)
        case .edit: edit(image)
        case .review: review(image)
        case .cutout: cutout(image)
        }
    }
    func fromClipboard(_ action:ImageAction) {
        dismiss()
        guard let value = NSImage(pasteboard:.general),
              let image = value.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
            problem(SnapError(L("剪贴板中没有可用的图片。","The clipboard doesn’t contain an image."))); return
        }
        useImage(image,for:action)
    }
    func pickImages(_ action:ImageAction) {
        dismiss()
        if action == .cutout { Task.detached(priority:.userInitiated) { await CutoutEngine.prepare() } }
        if action == .review { Task.detached(priority:.userInitiated) { await Recognition.prepare() } }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png,.jpeg,.heic,.tiff,.gif,.bmp,.webP]
        p.allowsMultipleSelection = false; p.canChooseDirectories = false
        p.message = switch action {
        case .cutout: L("选择要抠图的图片","Choose an image to remove its background")
        case .review: L("选择需要识别的图片","Choose an image to recognize text")
        case .edit: L("选择需要标注的图片","Choose an image to annotate")
        case .pin: L("选择要置顶的图片","Choose an image to pin")
        }
        NSApp.activate()
        guard p.runModal() == .OK,let url = p.url else { return }
        Task {
            do {
                let cg = try await Task.detached(priority:.userInitiated) { try Images.readFile(url) }.value
                self.useImage(cg,for:action)
            } catch { problem(error) }
        }
    }
    func combine(_ selection:[UUID],horizontal:Bool) {
        let shots = selection.compactMap { id in history.items.first(where:{ $0.id == id }) }
        Task {
            do {
                let image = try await Task.detached(priority:.userInitiated) {
                    let images = shots.compactMap { Images.read($0.original) }
                    guard images.count == selection.count else { throw SnapError(L("有图片已失效，请重新选择。","An image is no longer available. Select the images again.")) }
                    return try Images.combined(images,horizontal:horizontal)
                }.value
                edit(image)
            } catch { problem(error) }
        }
    }
    func edit(_ image:CGImage) { buildEditor(image) }
    func openProject() { buildEditor(nil) }
    func application(_ application:NSApplication, open urls:[URL]) {
        for url in urls where url.isFileURL && url.pathExtension.lowercased() == "snaplet" {
            buildEditor(nil,project:url)
        }
    }
    private func buildEditor(_ image:CGImage?, project:URL? = nil) {
        dismiss()
        let id = UUID()
        let copy: (CGImage) -> Void = { [weak self] in self?.copyImage($0) }
        let save: (CGImage) -> Bool = { [weak self] in self?.saveAs($0) ?? false }
        let pin: (CGImage) -> Void = { [weak self] in self?.pin($0) }
        let close: () -> Void = { [weak self] in self?.editors[id] = nil }
        attempt {
            let editor:EditorController
            if let image { editor = EditorController(image:image,onCopy:copy,onSave:save,onPin:pin,onClose:close) }
            else if let project {
                editor = try EditorController.loadProject(at:project,onCopy:copy,onSave:save,onPin:pin,onClose:close)
            } else {
                NSApp.activate()
                guard let loaded = try EditorController.openProject(onCopy:copy,onSave:save,onPin:pin,onClose:close)
                else { return }
                editor = loaded
            }
            editor.onRecognize = { [weak self] in self?.review($0) }
            editor.onCutout = { [weak self] in self?.cutout($0) }
            editors[id] = editor; editor.show()
        }
    }
    func cutout(_ image:CGImage) {
        dismiss()
        let id = UUID()
        let controller = CutoutWindow(image:image, app:self) { [weak self] in self?.cutouts[id] = nil }
        cutouts[id] = controller
        controller.show()
    }
    func review(_ image:CGImage) { review(image,initial:nil) }
    func review(_ image:CGImage,initial:Recognition.Result?) {
        dismiss()
        let id = UUID()
        let panel = RecognitionPanel(image:image,initial:initial,onCopy:{ [weak self] in self?.copyText($0) },
                                     onClose:{ [weak self] in self?.reviews[id] = nil })
        reviews[id] = panel; panel.show()
    }
    func pin(_ image:CGImage,screen:NSScreen? = nil,source:Shot? = nil) {
        dismiss()
        guard let screen = screen ?? targetScreen else { return }
        let id = UUID()
        let win = PinWindow(image,app:self,screen:screen,source:source) { [weak self] in
            self?.pins[id] = nil; self?.pinCount = self?.pins.count ?? 0
        }
        pins[id] = win; pinCount = pins.count; win.orderFrontRegardless()
    }
    func unlockPins() { for pin in pins.values { pin.ignoresMouseEvents = false } }
    func closePins() { for pin in Array(pins.values) { pin.close() } }
    func saveShot(_ shot:Shot) {
        dismiss()
        let picker = ImageSaver(hdr:shot.isHDR)
        NSApp.activate()
        guard let file = picker.pick() else { return }
        let format = picker.format
        Task {
            do {
                try await Task.detached(priority:.userInitiated) {
                    try shot.export(format).write(to:file,options:.atomic)
                }.value
                notice(L("已保存 ","Saved ")+file.lastPathComponent)
            } catch { problem(error) }
        }
    }
    func save(_ image:CGImage) { _ = saveAs(image) }
    private func saveAs(_ image:CGImage) -> Bool {
        dismiss()
        let picker = ImageSaver()
        NSApp.activate()
        guard let file = picker.pick() else { return false }
        do {
            let data = try Images.data(image,format:picker.format)
            try data.write(to:file,options:.atomic)
            notice(L("已保存 ","Saved ")+file.lastPathComponent)
            return true
        } catch { problem(error); return false }
    }
    func showSettings(page:Int = 0) {
        dismiss()
        let window = settings ?? NSWindow(contentRect:NSRect(x:0,y:0,width:510,height:604),
                                          styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title = L("Snaplet 设置","Snaplet Settings")
        window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = NSHostingView(rootView:PreferencesView(app:self,page:page,keys:shortcuts))
        if settings == nil { window.center() }
        settings = window
        NSApp.activate(); window.makeKeyAndOrderFront(nil)
    }
    func showHistory() {
        dismiss()
        attempt { try history.prune() }
        if gallery == nil {
            let win = NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:530),
                               styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            win.title = L("截图历史","Capture History"); win.isReleasedWhenClosed = false; win.delegate = self
            win.contentView = NSHostingView(rootView:HistoryView(app:self,history:history))
            win.contentMinSize = NSSize(width:572,height:350); win.center()
            gallery = win
        }
        NSApp.activate(); gallery?.makeKeyAndOrderFront(nil)
    }
    func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === settings { shortcuts.stopListening() }
        if let panel = palette, notification.object as? NSWindow === panel {
            DispatchQueue.main.async { [weak self,weak panel] in
                if let panel, self?.palette === panel, !panel.isKeyWindow { self?.dismiss() }
            }
        }
    }
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === palette { palette = nil }
        if notification.object as? NSWindow === settings { shortcuts.stopListening(); settings = nil }
        if notification.object as? NSWindow === gallery { gallery = nil }
    }
}

@MainActor private final class ImageSaver: NSObject {
    private let p = NSSavePanel()
    private let dropdown = NSPopUpButton(frame:.zero,pullsDown:false)
    private let hdr: Bool
    private(set) var format: Format
    init(hdr:Bool = false) {
        self.hdr = hdr
        format = hdr ? .heic : Format.preferred
        super.init()
    }
    func pick() -> URL? {
        dropdown.addItems(withTitles:Format.allCases.map { hdr ? ($0 == .heic ? "HEIC · HDR" : $0.name + " · SDR") : $0.name })
        dropdown.selectItem(at:Format.allCases.firstIndex(of:format) ?? 0)
        dropdown.target = self; dropdown.action = #selector(updateType)
        let accessory = NSStackView(views:[NSTextField(labelWithString:L("图片格式","Image format")),dropdown])
        accessory.spacing = 12; accessory.edgeInsets = .init(top:5,left:15,bottom:5,right:15)
        accessory.setFrameSize(accessory.fittingSize)
        p.accessoryView = accessory
        p.nameFieldStringValue = Images.name(format.rawValue)
        p.allowedContentTypes = [format.type]; p.canCreateDirectories = true; p.isExtensionHidden = false
        return p.runModal() == .OK ? p.url : nil
    }
    @objc func updateType() {
        format = Format.allCases[dropdown.indexOfSelectedItem]
        let stem = (p.nameFieldStringValue as NSString).deletingPathExtension
        p.allowedContentTypes = [format.type]
        p.nameFieldStringValue = stem + "." + format.rawValue
    }
}
