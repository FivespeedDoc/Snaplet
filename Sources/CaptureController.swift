import AppKit
import ScreenCaptureKit

private extension NSScreen {
    var captureDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
final class CaptureController {
    var includeShadow = false
    var hideDesktopIcons = false
    var includeCursor = false
    var preferHDR = false
    var onColorCopied: ((String, NSScreen) -> Void)?
    private var session: CaptureSession?
    private var lastRegion: CaptureRegion?
    var hasLastRegion: Bool { lastRegion != nil }

    func start(_ mode: CaptureMode, completion: @escaping (Result<CGImage?, Error>, NSScreen?) -> Void) {
        start(mode, on: nil, completion: completion)
    }

    func start(_ mode: CaptureMode, on targetScreen: NSScreen?,
               completion: @escaping (Result<CGImage?, Error>, NSScreen?) -> Void) {
        let id = mode == .display ? targetScreen.map { $0.captureDisplayID ?? kCGNullDirectDisplay } : nil
        begin(.image(mode), displayID: id, value: \.image, completion: completion)
    }

    func repeatRegion(completion: @escaping (Result<CGImage?, Error>, NSScreen?) -> Void) {
        guard let lastRegion else { completion(.failure(CaptureFailure.noRegion), nil); return }
        begin(.repeatRegion(lastRegion), displayID: lastRegion.displayID, value: \.image, completion: completion)
    }

    /// Returns points relative to the captured screen's upper left, for SCStreamConfiguration.sourceRect.
    func selectRegion(completion: @escaping (Result<CGRect?, Error>, NSScreen?) -> Void) {
        begin(.region, value: \.region, completion: completion)
    }

    func selectWindow(completion: @escaping (Result<SCWindow?, Error>, NSScreen?) -> Void) {
        begin(.window, value: \.window, completion: completion)
    }

    /// Returns #RRGGBB in sRGB. The caller chooses how to present or copy it.
    func pickColor(completion: @escaping (Result<String?, Error>, NSScreen?) -> Void) {
        begin(.color, value: \.color, completion: completion)
    }

    func cancel() { session?.cancel() }

    private func begin<T>(_ request: CaptureRequest, displayID: CGDirectDisplayID? = nil, value: KeyPath<CaptureOutput, T?>,
                          completion: @escaping (Result<T?, Error>, NSScreen?) -> Void) {
        let previous = session
        let next = CaptureSession(request: request, includeShadow: includeShadow,
                                  hideDesktopIcons: hideDesktopIcons, includeCursor: includeCursor, preferHDR: preferHDR)
        next.reply = { [weak self, weak next] result, screen in
            if self?.session === next { self?.session = nil }
            if case let .success(output) = result, let region = output.remembered { self?.lastRegion = region }
            completion(result.map { $0[keyPath: value] }, screen)
            if case let .success(output) = result, let copied = output.copied, let screen {
                self?.onColorCopied?(copied, screen)
            }
        }
        session = next
        previous?.cancel()
        // A cancellation callback may itself have started a different operation.
        if session === next { next.start(on: displayID) }
    }

    deinit {
        if let session { Task { @MainActor in session.cancel() } }
    }
}

private enum CaptureRequest: Equatable {
    case image(CaptureMode), repeatRegion(CaptureRegion), region, window, color

    var isScreenshot: Bool {
        switch self {
        case .image, .repeatRegion: return true
        default: return false
        }
    }

    var singleDisplay: Bool {
        switch self {
        case .image(.display), .repeatRegion: return true
        default: return false
        }
    }
}

private struct CaptureOutput {
    var image: CGImage?
    var region: CGRect?
    var window: SCWindow?
    var color: String?
    var copied: String?
    var remembered: CaptureRegion?
}

private enum CaptureFailure: LocalizedError {
    case displayChanged, timeout, pixels, clipboard, noRegion

    var errorDescription: String? {
        switch self {
        case .displayChanged: return L("显示器配置已变化，请重新选择。", "The display configuration changed. Select the area again.")
        case .timeout: return L("读取画面超时，请重试。", "Screen capture timed out. Try again.")
        case .pixels: return L("无法读取所选位置的像素，请重新选择。", "Couldn’t read the selected pixels. Make a new selection.")
        case .clipboard: return L("无法将色值写入剪贴板。", "Couldn’t copy the color to the clipboard.")
        case .noRegion: return L("请先框选一次截图区域。", "Capture an area first.")
        }
    }
}

@MainActor
private final class CaptureSession {
    let request: CaptureRequest
    let includeShadow: Bool
    let hideDesktopIcons: Bool
    let includeCursor: Bool
    let preferHDR: Bool
    var reply: ((Result<CaptureOutput, Error>, NSScreen?) -> Void)?

    private var screen: NSScreen?
    private var panels = [CapturePanel]()
    private var windows = [(window: SCWindow, frame: CGRect)]()
    private var windowMode: Bool
    private var aspect = CaptureAspect.free
    private var anchor: CGPoint?
    private var focus: CaptureCanvas?
    private var pointer: CGPoint = .zero

    private var jobs = [Task<Void, Never>]()
    private var timeout: Task<Void, Never>?
    private var observers = [(NotificationCenter, NSObjectProtocol)]()

    init(request: CaptureRequest, includeShadow: Bool, hideDesktopIcons: Bool, includeCursor: Bool, preferHDR: Bool) {
        self.request = request
        self.includeShadow = includeShadow
        self.hideDesktopIcons = request.isScreenshot && hideDesktopIcons
        self.includeCursor = request.isScreenshot && includeCursor
        self.preferHDR = request.isScreenshot && preferHDR && request != .image(.text)
        windowMode = request == .window || request == .image(.window)
    }

    func start(on displayID: CGDirectDisplayID?) {
        let screens = NSScreen.screens
        if let displayID {
            screen = screens.first { $0.captureDisplayID == displayID }
        } else {
            let mouse = NSEvent.mouseLocation
            screen = screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? screens.first
        }
        guard let screen else { fail(CaptureFailure.displayChanged); return }
        let targets = request.singleDisplay ? [screen] : screens

        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.fail(CaptureFailure.displayChanged) }
        observe(.default, L10n.didChange) { $0.refresh(shift: NSEvent.modifierFlags.contains(.shift)) }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observe(NSWorkspace.shared.notificationCenter, name) { $0.cancel() }
        }
        armTimeout()
        submit({
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }) { session, content in
            try session.freeze(content, screens: targets)
        }
    }

    func cancel() { finish(.success(CaptureOutput())) }
    private func fail(_ error: Error) { finish(.failure(error)) }

    private func finish(_ result: Result<CaptureOutput, Error>) {
        guard let reply else { return }
        self.reply = nil
        timeout?.cancel()
        jobs.forEach { $0.cancel() }
        jobs.removeAll()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
        dismissPanels()
        reply(result, screen)
    }

    private func dismissPanels() {
        focus = nil
        windows.removeAll()
        for panel in panels {
            panel.canvas.onEvent = nil
            panel.orderOut(nil)
        }
        panels.removeAll()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         perform: @escaping @MainActor (CaptureSession) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.reply != nil { perform(self) }
            }
        }
        observers.append((center, token))
    }

    // The deadline applies to system capture only. Selecting a region has no time limit.
    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.fail(CaptureFailure.timeout)
        }
    }

    private func submit<T>(_ operation: @escaping @MainActor () async throws -> T,
                           receive: @escaping @MainActor (CaptureSession, T) throws -> Void) {
        jobs.append(Task { [weak self] in
            do {
                try Task.checkCancellation()
                let value = try await operation()
                guard !Task.isCancelled, let self, self.reply != nil else { return }
                try receive(self, value)
            } catch {
                if !Task.isCancelled { self?.fail(error) }
            }
        })
    }

    // Start one independent still request per screen. No overlay is shown until
    // all replies have arrived, so panels can never enter a later display image.
    private func freeze(_ content: SCShareableContent, screens: [NSScreen]) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == pid }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let excluded = ownApps.isEmpty || hideDesktopIcons ? content.windows.filter { window in
            if ownApps.isEmpty && window.owningApplication?.processID == pid { return true }
            return hideDesktopIcons && window.windowLayer == iconLevel
                && window.owningApplication?.bundleIdentifier == "com.apple.finder"
        } : []
        if (request.isScreenshot && !request.singleDisplay) || request == .window,
           let primary = screens.first {
            windows = Self.orderedWindows(content.windows, excluding: pid, primary: primary.frame)
        }
        for screen in screens {
            let id = screen.captureDisplayID
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw CaptureFailure.displayChanged
            }
            // An exception outside the excluded apps is removed from the result.
            let filter = ownApps.isEmpty
                ? SCContentFilter(display: display, excludingWindows: excluded)
                : SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: excluded)
            let config = try configuration(filter, fallback: screen.frame.size, screen: screen)
            if case let .repeatRegion(region) = request {
                let size = CGSize(width: config.width, height: config.height)
                guard region.matches(displayID: id, points: screen.frame.size, pixels: size) else {
                    throw CaptureFailure.displayChanged
                }
            }
            submit({
                try await Self.still(filter,config)
            }) { session, image in
                if session.request == .image(.display) {
                    session.finish(.success(CaptureOutput(image: image)))
                    return
                }
                if case let .repeatRegion(region) = session.request {
                    let size = CGSize(width: image.width, height: image.height)
                    guard region.matches(displayID: screen.captureDisplayID, points: screen.frame.size, pixels: size) else {
                        throw CaptureFailure.displayChanged
                    }
                    guard let result = CaptureRaster.crop(image, to: region.rect) else { throw CaptureFailure.pixels }
                    session.finish(.success(CaptureOutput(image: result)))
                    return
                }
                session.panels.append(CapturePanel(screen: screen, image: image))
                if session.panels.count == screens.count { session.presentPanels() }
            }
        }
    }

    private func configuration(_ filter: SCContentFilter, fallback: CGSize, screen: NSScreen) throws -> SCStreamConfiguration {
        let points = filter.contentRect.isEmpty ? fallback : filter.contentRect.size
        let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : screen.backingScaleFactor
        let width = (points.width * scale).rounded(), height = (points.height * scale).rounded()
        guard width > 0, height > 0, width.isFinite, height.isFinite else { throw CaptureFailure.pixels }
        let config = preferHDR ? SCStreamConfiguration(preset:.captureHDRScreenshotCanonicalDisplay) : SCStreamConfiguration()
        config.width = Int(width)
        config.height = Int(height)
        config.captureResolution = .best
        config.showsCursor = includeCursor
        return config
    }

    private static func still(_ filter:SCContentFilter, _ config:SCStreamConfiguration) async throws -> CGImage {
        do {
            return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        } catch {
            try Task.checkCancellation()
            guard config.captureDynamicRange != .SDR else { throw error }
            // Preserve the same filter, dimensions and exclusion rules if a
            // display/driver rejects half-float capture.
            let fallback = SCStreamConfiguration()
            fallback.width = config.width; fallback.height = config.height
            fallback.captureResolution = config.captureResolution
            fallback.showsCursor = config.showsCursor
            fallback.ignoreShadowsSingleWindow = config.ignoreShadowsSingleWindow
            fallback.ignoreGlobalClipSingleWindow = config.ignoreGlobalClipSingleWindow
            fallback.includeChildWindows = config.includeChildWindows
            fallback.backgroundColor = config.backgroundColor
            return try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:fallback)
        }
    }

    private func choose(_ window: SCWindow, on screen: NSScreen) {
        if request == .window {
            finish(.success(CaptureOutput(window: window)))
            return
        }
        // An independent window filter also captures areas occluded by other windows.
        dismissPanels()
        armTimeout()
        do {
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = try configuration(filter, fallback: window.frame.size, screen: screen)
            config.ignoreShadowsSingleWindow = !includeShadow
            config.ignoreGlobalClipSingleWindow = true
            config.includeChildWindows = false
            config.backgroundColor = CGColor.clear
            submit({
                try await Self.still(filter,config)
            }) { session, image in
                session.finish(.success(CaptureOutput(image: image)))
            }
        } catch { fail(error) }
    }

    private static func orderedWindows(_ windows: [SCWindow], excluding pid: pid_t,
                                       primary: CGRect) -> [(SCWindow, CGRect)] {
        let eligible = windows.filter { window in
            guard let owner = window.owningApplication, owner.processID != pid else { return false }
            return window.isOnScreen && window.windowLayer == 0 && !window.frame.isEmpty
        }
        // SCShareableContent provides no z-order guarantee. Read WindowServer's
        // front-to-back IDs once, before our own panels exist.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]]
        let indexed = Dictionary(eligible.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        let ordered: [SCWindow] = info?.compactMap { record in
            guard let id = record[kCGWindowNumber as String] as? CGWindowID,
                  (record[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0 else { return nil }
            return indexed[id]
        } ?? eligible
        return ordered.map { ($0, CaptureGeometry.appKitFrame($0.frame, primary: primary)) }
    }
}

private extension CaptureSession {
    func presentPanels() {
        timeout?.cancel()
        jobs.removeAll()
        for panel in panels {
            panel.canvas.onEvent = { [weak self] in self?.handle($0, on: $1) }
            panel.canvas.onCancel = { [weak self] in self?.cancel() }
        }
        let mouse = NSEvent.mouseLocation
        guard let initial = panels.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? panels.first else {
            fail(CaptureFailure.displayChanged)
            return
        }
        focus = initial.canvas
        pointer = initial.convertPoint(fromScreen: mouse)
        refresh(shift: false)
        for panel in panels { panel.orderFrontRegardless() }
        initial.makeKey()
        initial.makeFirstResponder(initial.canvas)
        observe(.default, NSWindow.didResignKeyNotification) { session in
            // Switching monitors also transfers key status. Let AppKit finish the
            // transfer before deciding that the user actually left our panels.
            Task { @MainActor [weak session] in
                guard let session, !session.panels.isEmpty else { return }
                if !session.panels.contains(where: \.isKeyWindow) { session.cancel() }
            }
        }
    }

    func handle(_ event: NSEvent, on canvas: CaptureCanvas) {
        guard reply != nil else { return }
        if event.type == .rightMouseDown { cancel(); return }
        let shift = event.modifierFlags.contains(.shift)
        if event.type == .flagsChanged { refresh(shift: shift); return }
        if event.type == .keyDown {
            switch event.keyCode {
            case 53: cancel()
            case 49 where !event.isARepeat && request.isScreenshot && anchor == nil:
                windowMode.toggle()
                refresh(shift: shift)
            case 15 where !event.isARepeat && !windowMode && request != .color:
                aspect = aspect.next
                refresh(shift: shift)
            case 8 where request.isScreenshot || request == .color:
                if let focus { chooseColor(focus) }
            case 36, 76:
                if let focus { confirm(focus, shift: shift) }
            case 123...126 where request == .color:
                if let focus {
                    let pixels = focus.grid.pixels
                    let dx: CGFloat = event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : 0
                    let dy: CGFloat = event.keyCode == 125 ? 1 : event.keyCode == 126 ? -1 : 0
                    let last = focus.grid.sample(at: pointer)
                    let point = CGPoint(x: min(max(last.x + dx, 0), pixels.width - 1),
                                        y: min(max(last.y + dy, 0), pixels.height - 1))
                    let cell = focus.grid.viewRect(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
                    pointer = CGPoint(x: cell.midX, y: cell.midY)
                    refresh(shift: false)
                }
            default: break
            }
            return
        }

        // A drag always belongs to the display where it began. AppKit keeps
        // forwarding mouseDragged and mouseUp to that same window across seams.
        if anchor != nil && canvas !== focus { return }
        focus = canvas
        pointer = canvas.convert(event.locationInWindow, from: nil)
        if event.type == .leftMouseDown && !windowMode && request != .color { anchor = pointer }
        if event.type == .leftMouseUp { confirm(canvas, shift: shift) }
        else { refresh(shift: shift) }
    }

    func hitWindow(_ canvas: CaptureCanvas) -> (window: SCWindow, frame: CGRect)? {
        let frame = canvas.display.frame
        let point = CGPoint(x: frame.minX + pointer.x, y: frame.minY + pointer.y)
        return windows.first { NSMouseInRect(point, $0.frame, false) }
    }

    func confirm(_ canvas: CaptureCanvas, shift: Bool) {
        screen = canvas.display
        if request == .color { chooseColor(canvas); return }
        if windowMode {
            if let hit = hitWindow(canvas) { choose(hit.window, on: canvas.display) }
            else { refresh(shift: shift) }
            return
        }
        guard let start = anchor else { return }
        anchor = nil
        guard let pixels = canvas.grid.selection(from: start, to: pointer, square: shift, aspect: aspect) else {
            refresh(shift: shift)
            return
        }
        if request == .region {
            finish(.success(CaptureOutput(region: canvas.grid.sourceRect(pixels))))
        } else if let image = CaptureRaster.crop(canvas.image, to: pixels) {
            let region = canvas.display.captureDisplayID.map {
                CaptureRegion(displayID: $0, grid: canvas.grid, rect: pixels)
            }
            finish(.success(CaptureOutput(image: image, remembered: region)))
        } else {
            fail(CaptureFailure.pixels)
        }
    }

    func chooseColor(_ canvas: CaptureCanvas) {
        screen = canvas.display
        guard let hex = canvas.sampler.hex(in: canvas.image, at: canvas.grid.sample(at: pointer)) else {
            fail(CaptureFailure.pixels)
            return
        }
        if request == .color {
            finish(.success(CaptureOutput(color: hex)))
        } else {
            let board = NSPasteboard.general
            board.prepareForNewContents(with: UserDefaults.standard.bool(forKey:"localClipboard") ? [.currentHostOnly] : [])
            if board.setString(hex, forType: .string) { finish(.success(CaptureOutput(copied: hex))) }
            else { fail(CaptureFailure.clipboard) }
        }
    }

    func refresh(shift: Bool) {
        guard let focus else { return }
        screen = focus.display
        let hit = windowMode ? hitWindow(focus) : nil
        let crop = anchor.flatMap { focus.grid.selection(from: $0, to: pointer, square: shift, aspect: aspect) }
        for panel in panels {
            let canvas = panel.canvas
            let display = canvas.display.frame
            var mark = CaptureMark()
            mark.windowMode = windowMode
            if let hit {
                let rect = hit.frame.intersection(display)
                if !rect.isEmpty {
                    mark.selection = rect.offsetBy(dx: -display.minX, dy: -display.minY)
                }
            }
            if canvas === focus {
                mark.pointer = pointer
                if let crop {
                    let rect = canvas.grid.viewRect(crop)
                    mark.selection = rect
                    mark.label = "\(Int(crop.width)) × \(Int(crop.height))"
                    if let anchor, shift || aspect != .free {
                        mark.pointer = CGPoint(x: anchor.x > rect.midX ? rect.minX : rect.maxX,
                                               y: anchor.y > rect.midY ? rect.minY : rect.maxY)
                        mark.hint = shift ? L("⇧ 正方形", "⇧ Square") :
                            L("\(aspect.title)   ·   R 切换比例", "\(aspect.title)   ·   R Change aspect ratio")
                    }
                } else if let hit {
                    mark.label = hit.window.owningApplication?.applicationName
                }
                if anchor == nil { mark.hint = hint(windowFound: hit != nil) }
            }
            canvas.mark = mark
        }
    }

    func hint(windowFound: Bool) -> String {
        if windowMode {
            let action = windowFound ? L("点击选择窗口", "Click to select window") : L("移到要截取的窗口上", "Hover over a window")
            let toggle = request.isScreenshot ? L("   ·   空格切换框选", "   ·   Space Select area") : ""
            return action + toggle + L("   ·   Esc 取消", "   ·   Esc Cancel")
        }
        let ratio = aspect == .free ? L("R 比例", "R Aspect ratio") : "R \(aspect.title)"
        switch request {
        case .color:
            return L("点击取色   ·   方向键微调   ·   回车确认   ·   Esc 取消",
                     "Click to pick a color   ·   Arrow keys to adjust   ·   Return Confirm   ·   Esc Cancel")
        case .region:
            return L("拖动选择区域   ·   \(ratio)   ·   ⇧ 正方形   ·   Esc 取消",
                     "Drag to select an area   ·   \(ratio)   ·   ⇧ Square   ·   Esc Cancel")
        default:
            let verb = request == .image(.text) ? L("框选文字或二维码", "Select text or a QR code") : L("拖动截图", "Drag to capture")
            return verb + L("   ·   空格选窗口   ·   \(ratio)   ·   ⇧ 正方形   ·   C 取色   ·   Esc 取消",
                            "   ·   Space Select window   ·   \(ratio)   ·   ⇧ Square   ·   C Pick color   ·   Esc Cancel")
        }
    }
}
