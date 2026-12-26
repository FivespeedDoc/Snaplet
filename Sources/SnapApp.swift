import SwiftUI
import ScreenCaptureKit

#if !TESTS
@main enum Snaplet {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = SnapApp()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif

@MainActor private final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor final class SnapApp: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    let shortcuts = ShortcutCenter()
    let history = History()
    let capture = CaptureController()
    let quick = FloatPresenter()
    let flash = FloatPresenter()
    let popover = NSPopover()
    var status: NSStatusItem?
    var palette: NSPanel?
    var settings: NSWindow?
    var gallery: NSWindow?
    var pins = [UUID:PinWindow]()
    var editors = [UUID:EditorController]()
    var cutouts = [UUID:CutoutWindow]()
    var reviews = [UUID:RecognitionPanel]()
    var movies = [UUID:MovieExportController]()
    @Published var pinCount = 0
    @Published var scroll: ScrollSession?
    @Published var recorder: MovieRecorder?
    @Published var timeLabel = ""
    @Published var countdown: Task<Void,Never>?
    var ticker: Task<Void,Never>?
    var capturing = false
    var operation = UUID()
    var recognitionTask: Task<Void,Never>?
    private var statusIcon = ""
    private var housekeeper: Timer?
    var permissionRequested = false
    var preferences: UserDefaults { .standard }
    var targetScreen: NSScreen? { NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation,$0.frame,false) } ?? NSScreen.main }

    func applicationDidFinishLaunching(_ notification: Notification) {
        preferences.register(defaults:["after":"copy","preview":true,"previewSeconds":8,"fileFormat":"png","hdrScreenshots":true,
                                     "historyDays":0,"fps":30,"edge":2560,"movieCursor":true])
        installMenu()
        let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status = item
        item.button?.target = self; item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        item.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        setStatus()
        shortcuts.action = { [weak self] cmd in
            DispatchQueue.main.async { self?.perform(cmd) }
        }
        shortcuts.load()
        capture.onColorCopied = { [weak self] hex,screen in self?.notice(L("已复制 \(hex)","Copied \(hex)"),icon:"eyedropper",screen:screen) }
        popover.behavior = .transient
        // Load Vision using a small synthetic sample, never the screen or clipboard.
        // Keep this out of the launch and hot-key event paths.
        Task.detached(priority:.utility) {
            try? await Task.sleep(for:.milliseconds(600))
            await Recognition.prepare()
        }
        Task {
            do { try await history.load() } catch { problem(error) }
        }
        // Cold launches stay in the menu bar. Only user actions open the panel.
        updateRetentionTimer()
    }
    func updateRetentionTimer() {
        housekeeper?.invalidate()
        housekeeper = nil
        guard history.days > 0 else { return }
        housekeeper = Timer.scheduledTimer(withTimeInterval:600,repeats:true) { [weak self] _ in
            Task { @MainActor in try? self?.history.prune() }
        }
        housekeeper?.tolerance = 30
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        dismiss(); showHome()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if recorder != nil { stopMovie(); return .terminateCancel }
        if let scroll {
            let prompt = NSAlert()
            prompt.messageText = L("滚动截图还未完成","Scrolling capture is still in progress")
            prompt.addButton(withTitle:L("继续截图","Keep Capturing"))
            prompt.addButton(withTitle:L("放弃截图并退出","Discard and Quit")).hasDestructiveAction = true
            if prompt.runModal() != .alertSecondButtonReturn { return .terminateCancel }
            scroll.cancel()
        }
        for movie in Array(movies.values) {
            movie.requestClose()
            if movie.needsConfirmation || movies.values.contains(where:{ $0 === movie }) { return .terminateCancel }
        }
        for editor in Array(editors.values) where !editor.requestClose() { return .terminateCancel }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        recognitionTask?.cancel()
        scroll?.cancel(); capture.cancel()
        cancelDelay(); ticker?.cancel(); housekeeper?.invalidate()
        closePins()
    }
    func setLanguage(_ choice:AppLanguage) {
        L10n.apply(choice)
        preferences.set(choice.rawValue,forKey:L10n.key)
        installMenu()
        settings?.title = L("Snaplet 设置","Snaplet Settings")
        gallery?.title = L("截图历史","Capture History")
        // The menu bar popover is created on first use, including after a switch.
        if popover.isShown { popover.performClose(nil) }
        popover.contentViewController = nil
        if palette != nil { dismiss(); showHome() }
        if scroll != nil { setStatus("rectangle.dashed",title:L(" 长截图"," Scrolling")) }
        else { refreshStatusHelp() }
    }
    private func installMenu() {
        let menu = NSMenu()
        func add(_ title:String,_ sections:[(String,String,String)]) {
            let main = NSMenuItem(); let sub = NSMenu(title:title)
            menu.addItem(main); main.submenu = sub
            for (name,selector,shortcut) in sections {
                let item = sub.addItem(withTitle:name,action:NSSelectorFromString(selector),keyEquivalent:shortcut.lowercased())
                if shortcut != shortcut.lowercased() { item.keyEquivalentModifierMask = [.command,.shift] }
            }
        }
        add("Snaplet",[(L("退出 Snaplet","Quit Snaplet"),"terminate:","q")])
        add(L("文件","File"),[(L("关闭","Close"),"performClose:","w")])
        add(L("编辑","Edit"),[(L("撤销","Undo"),"undo:","z"),(L("重做","Redo"),"redo:","Z"),(L("剪切","Cut"),"cut:","x"),(L("复制","Copy"),"copy:","c"),
                  (L("粘贴","Paste"),"paste:","v"),(L("全选","Select All"),"selectAll:","a")])
        NSApp.mainMenu = menu
    }
    func setStatus(_ icon:String = "viewfinder",title:String = "",red:Bool = false) {
        guard let button = status?.button else { return }
        if statusIcon != icon {
            let img = NSImage(systemSymbolName:icon,accessibilityDescription:"Snaplet")
            img?.isTemplate = true
            button.image = img
            statusIcon = icon
        }
        button.contentTintColor = red ? .systemRed : nil
        button.title = title
        refreshStatusHelp()
    }
    private func refreshStatusHelp() {
        status?.button?.toolTip = recorder != nil ? L("停止录制","Stop Recording") : (countdown != nil ? L("取消倒计时","Cancel Timer") : L("Snaplet · 截图和录屏","Snaplet · Capture and Record"))
    }
    @objc private func toggle() {
        if let event = NSApp.currentEvent, let button = status?.button,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            dismiss()
            let menu = NSMenu()
            menu.addItem(withTitle:L("打开主面板","Show Snaplet"),action:#selector(openFromStatusMenu),keyEquivalent:"").target = self
            menu.addItem(withTitle:L("设置…","Settings…"),action:#selector(openSettingsFromMenu),keyEquivalent:",").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle:L("退出 Snaplet","Quit Snaplet"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q").target = NSApp
            menu.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.minY),in:button)
            return
        }
        if recorder != nil { stopMovie(); return }
        if countdown != nil { cancelDelay(); return }
        if popover.isShown || palette != nil { dismiss() } else { showHome() }
    }
    @objc private func openSettingsFromMenu() { showSettings() }
    @objc private func openFromStatusMenu() {
        // Native menu tracking temporarily owns the anchor. Wait for it to close.
        DispatchQueue.main.async { [weak self] in self?.showHome() }
    }
    func showHome() {
        if palette != nil { dismiss() }
        attempt { try history.prune() }
        guard let button = status?.button, let host = button.window,
              let screen = host.screen, !button.bounds.isEmpty else {
            showUnanchoredMenu()
            return
        }
        let anchor = host.convertToScreen(button.convert(button.bounds,to:nil))
        guard anchor.intersects(screen.frame), status?.isVisible == true else {
            showUnanchoredMenu()
            return
        }
        if popover.contentViewController == nil {
            let controller = NSHostingController(rootView:Home(app:self))
            controller.sizingOptions = [.preferredContentSize]
            popover.contentViewController = controller
        }
        // Keep the real status item as the positioning view. AppKit handles
        // screen scale, edge clamping and the active menu bar on each display.
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        popover.contentViewController?.view.window?.makeKey()
        if !popover.isShown { showUnanchoredMenu() }
    }
    // A hidden menu bar item can be unreachable on a crowded display.
    private func showUnanchoredMenu() {
        guard let screen = targetScreen, palette == nil else { return }
        let view = NSHostingView(rootView:Home(app:self,floating:true)
            .snapControlSurface(radius:26))
        view.sizingOptions = [.minSize, .maxSize, .preferredContentSize]
        let panel = CommandPanel(contentRect:NSRect(origin:.zero,size:view.fittingSize),
                                 styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.isMovableByWindowBackground = true
        panel.level = .floating; panel.collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary]
        panel.setFrameTopLeftPoint(NSPoint(x:max(screen.visibleFrame.minX,screen.visibleFrame.maxX-panel.frame.width-12),
                                          y:screen.visibleFrame.maxY-6))
        panel.delegate = self; panel.setAccessibilityLabel("Snaplet"); palette = panel
        panel.makeKeyAndOrderFront(nil)
    }
    func dismiss() {
        if popover.isShown { popover.performClose(nil) }
        if let win = palette { palette = nil; win.delegate = nil; win.close() }
    }
    func notice(_ message:String,icon:String = "checkmark.circle.fill",screen:NSScreen? = nil) {
        flash.present(FlashNotice(text:message,icon:icon),at:screen ?? targetScreen,duration:2,toast:true)
    }
    func attempt(_ block:()throws->Void) {
        do { try block() } catch { problem(error) }
    }
    func problem(_ error:Error) {
        if error is CancellationError { return }
        let alert = NSAlert()
        alert.messageText = "Snaplet"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle:L("好","OK"))
        NSApp.activate()
        alert.runModal()
    }
    func privacySettings() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    private func authorized() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !permissionRequested {
            permissionRequested = true
            if CGRequestScreenCaptureAccess() || CGPreflightScreenCaptureAccess() { return true }
        }
        let alert = NSAlert()
        alert.messageText = L("允许 Snaplet 读取屏幕","Allow Snaplet to capture your screen")
        alert.informativeText = L("请在「隐私与安全性」的屏幕与系统音频录制中打开 Snaplet。如果 macOS 提示，请退出并重新打开应用。也可以直接导入图片进行标注和文字识别。","Enable Snaplet in Privacy & Security → Screen & System Audio Recording. If prompted, quit and reopen Snaplet. You can also import images to annotate them or recognize text.")
        alert.addButton(withTitle:L("打开系统设置","Open System Settings")); alert.addButton(withTitle:L("取消","Cancel"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { privacySettings() }
        return false
    }
    func perform(_ cmd:Command,delay:Int = 0,scope:MovieScope = .area) {
        guard NSApp.modalWindow == nil, shortcuts.listening == nil else { return }
        if cmd == .menu && !capturing {
            if popover.isShown || palette?.isVisible == true { dismiss() }
            else { showHome() }
            return
        }
        dismiss()
        if recorder != nil {
            if cmd == .movie { stopMovie() }
            else { notice(L("正在录屏，点菜单栏停止","Recording. Click the menu bar icon to stop."),icon:"record.circle") }
            return
        }
        if let scroll {
            if cmd == .scroll || cmd == .horizontal { scroll.finish() }
            return
        }
        if countdown != nil { cancelDelay(); return }
        if capturing { capture.cancel(); return }
        if cmd == .history { showHistory(); return }
        if cmd == .last {
            if let shot = history.items.first { restore(shot) }
            else { notice(L("暂无截图","No Captures Yet"),icon:"clock") }
            return
        }
        guard authorized() else { return }
        quick.hide(); flash.hide()
        if cmd == .text || cmd == .review { Task.detached(priority:.userInitiated) { await Recognition.prepare() } }
        if cmd == .cutout { Task.detached(priority:.userInitiated) { await CutoutEngine.prepare() } }
        capture.preferHDR = preferences.bool(forKey:"hdrScreenshots") && [.area,.window,.display,.again,.pin].contains(cmd)
        capture.hideDesktopIcons = preferences.bool(forKey:"hideIcons")
        capture.includeShadow = preferences.bool(forKey:"shadow")
        capture.includeCursor = preferences.bool(forKey:"cursor")
        capturing = true
        recognitionTask?.cancel(); recognitionTask = nil
        operation = UUID()
        if delay > 0 {
            let screen = targetScreen
            countdown = Task {
                for value in (1...delay).reversed() {
                    setStatus("timer",title:" \(value)")
                    flash.present(FlashNotice(text:L("\(value) 秒后开始 · 点菜单栏取消","Starting in \(value)s · Click the menu bar icon to cancel"),icon:"timer"),at:screen,duration:1,toast:true)
                    do { try await Task.sleep(for:.seconds(1)) } catch { return }
                }
                countdown = nil; setStatus(); flash.hide()
                begin(cmd,scope:scope,screen:screen)
            }
        } else { begin(cmd,scope:scope,screen:targetScreen) }
    }
    func cancelDelay() {
        guard countdown != nil else { return }
        countdown?.cancel(); countdown = nil; capturing = false; setStatus(); flash.hide()
    }
    private func begin(_ cmd:Command,scope:MovieScope,screen:NSScreen?) {
        if cmd == .color {
            capture.pickColor { [weak self] result,display in
                guard let self else { return }
                self.capturing = false
                self.attempt {
                    if let hex = try result.get() { self.copyText(hex,caption:L("已复制 \(hex)","Copied \(hex)"),screen:display) }
                }
            }
        } else if cmd == .movie && scope == .screen {
            capturing = false
            if let screen { beginMovie(screen:screen) }
        } else if cmd == .movie && scope == .window {
            capture.selectWindow { [weak self] result,display in
                guard let self else { return }
                self.capturing = false
                self.attempt {
                    if let win = try result.get(),let display { self.beginMovie(screen:display,window:win) }
                }
            }
        } else if [.scroll,.horizontal,.movie].contains(cmd) {
            capture.selectRegion { [weak self] result,display in
                guard let self else { return }
                self.capturing = false
                self.attempt {
                    guard let rect = try result.get(),let display else { return }
                    if cmd == .movie { self.beginMovie(screen:display,rect:rect); return }
                    let session = ScrollSession(horizontal:cmd == .horizontal)
                    self.scroll = session
                    self.setStatus("rectangle.dashed",title:L(" 长截图"," Scrolling"))
                    session.start(screen:display,rect:rect) { [weak self] result in
                        guard let self else { return }
                        self.scroll = nil; self.setStatus()
                        self.attempt { if let image = try result.get() { self.receive(image,screen:display) } }
                    }
                }
            }
        } else {
            let kind: CaptureMode = switch cmd {
            case .window: .window
            case .display: .display
            case .review,.text: .text
            default: .area
            }
            let receiveImage: (Result<CGImage?,Error>, NSScreen?) -> Void = { [weak self] result,display in
                guard let self else { return }
                self.capturing = false
                self.attempt {
                    guard let image = try result.get() else { return }
                    switch cmd {
                    case .text: self.extract(image,screen:display)
                    case .review: self.review(image)
                    case .cutout: self.cutout(image)
                    case .pin: self.pinCapture(image,screen:display)
                    default: self.receive(image,screen:display)
                    }
                }
            }
            if cmd == .again { capture.repeatRegion(completion:receiveImage) }
            else { capture.start(kind,on:screen,completion:receiveImage) }
        }
    }
    private func beginMovie(screen:NSScreen,rect:CGRect? = nil,window:SCWindow? = nil) {
        let options = MovieOptions()
        let machine = MovieRecorder(options:options) { [weak self] result in
            guard let self else { return }
            self.ticker?.cancel(); self.ticker = nil
            self.recorder = nil; self.timeLabel = ""; self.setStatus()
            self.attempt {
                let url = try result.get(), id = UUID()
                let movie = MovieExportController(url:url,preferGIF:options.gif,preferHEVC:options.preferHEVC) { [weak self] in
                    self?.movies[id] = nil
                    try? FileManager.default.removeItem(at:url.deletingLastPathComponent())
                }
                self.movies[id] = movie; movie.show()
            }
        }
        machine.onIncomplete = { [weak self] text in self?.notice(text,icon:"exclamationmark.triangle") }
        recorder = machine
        timeLabel = L("正在准备录制…","Preparing to record…")
        setStatus("record.circle",title:" …",red:true)
        machine.onStart = { [weak self] in
            guard let self else { return }
            let start = ProcessInfo.processInfo.systemUptime
            self.ticker = Task {
                while !Task.isCancelled {
                    let n = Int(ProcessInfo.processInfo.systemUptime-start)
                    self.timeLabel = String(format:"%02d:%02d",n/60,n%60)
                    self.setStatus("stop.circle.fill",title:" "+self.timeLabel,red:true)
                    try? await Task.sleep(for:.seconds(1))
                }
            }
        }
        Task { await machine.begin(screen:screen,rect:rect,window:window) }
    }
    func stopMovie() {
        dismiss()
        ticker?.cancel()
        timeLabel = L("正在结束录制…","Finishing recording…")
        setStatus("stop.circle",title:" …",red:true)
        recorder?.stop()
    }
}
