import AppKit
import Combine

// A single in-memory page is both the source of the viewport and the reference
// for the final image. Never invoke the display reader or copy the result.
private struct TestPage {
    static let viewport = CGSize(width: 576, height: 320)
    static let frameCount = 13
    let image: CGImage
    let horizontal: Bool
    let scale: Int
    var length: Int { horizontal ? image.width : image.height }
    var direction: String { horizontal ? "Horizontal" : "Vertical" }

    @MainActor init(horizontal: Bool, scale: Int) throws {
        self.horizontal = horizontal
        self.scale = scale
        let names = ["Fjord", "Meadow", "Delta", "Harbor", "Lagoon", "Tundra", "Canyon", "Forest",
                     "Mesa", "Summit", "Valley", "Grove", "Reef", "Marsh", "Coast", "Island"]
        let colors = [0x80E3D1, 0xFFCA80, 0xB7BBFF, 0xFF9F93, 0xBFE887]
        let ink = NSColor(srgbRed: 0.05, green: 0.11, blue: 0.20, alpha: 1)
        let width = horizontal ? 144 : 576, height = horizontal ? 320 : 80
        let w = horizontal ? width * names.count : width, h = horizontal ? height : height * names.count
        guard let ctx = Images.bitmap(w * scale, h * scale) else { throw SnapError("Cannot allocate page") }
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        // Vary the bars along the scrolling axis so every crop has distinct edges.
        var seed: UInt32 = 2523
        for (i, name) in names.enumerated() {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: horizontal ? CGFloat(i * width) : 0, y: horizontal ? 0 : CGFloat(h - (i + 1) * height))
            let color = colors[i % colors.count]
            ctx.setFillColor(red: CGFloat(color >> 16) / 255, green: CGFloat(color >> 8 & 255) / 255,
                             blue: CGFloat(color & 255) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            (String(format: "SITE %02d", i + 1) as NSString).draw(at: CGPoint(x: 16, y: height - 28), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: ink
            ])
            (name as NSString).draw(at: CGPoint(x: 15, y: height - 59), withAttributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: ink
            ])
            ctx.setFillColor(ink.cgColor)
            for bar in 0..<(horizontal ? 19 : 10) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let value = Int(seed >> 16)
                let rect = horizontal ? CGRect(x: 16 + bar * 6, y: 18, width: 4, height: 24 + value % 196)
                                      : CGRect(x: 148, y: 11 + bar * 6, width: 32 + value % 380, height: 4)
                ctx.fill(rect)
            }
        }
        guard let page = ctx.makeImage() else { throw SnapError("Cannot render page") }
        image = page
    }

    func frame(_ index: Int) -> CGImage? {
        let width = Int(Self.viewport.width) * scale, height = Int(Self.viewport.height) * scale
        let step = (length - (horizontal ? width : height)) / (Self.frameCount - 1)
        return image.cropping(to: CGRect(x: horizontal ? index * step : 0, y: horizontal ? 0 : index * step,
                                         width: width, height: height))
    }

    func verify(_ output: CGImage) throws {
        guard output.width == image.width, output.height == image.height else {
            throw SnapError("Expected \(image.width) × \(image.height), got \(output.width) × \(output.height). Wait for Ready before Finish.")
        }
        // Normalize the two images to sRGB and ignore any padding at row ends.
        func rgba(_ input: CGImage) throws -> CGContext {
            guard let ctx = Images.bitmap(input.width, input.height) else { throw SnapError("Cannot compare pixels") }
            ctx.draw(input, in: CGRect(x: 0, y: 0, width: input.width, height: input.height))
            return ctx
        }
        let a = try rgba(image), b = try rgba(output)
        guard let lhs = a.data, let rhs = b.data else { throw SnapError("Missing pixel data") }
        try withExtendedLifetime((a, b)) {
            for y in 0..<output.height {
                if memcmp(lhs + y * a.bytesPerRow, rhs + y * b.bytesPerRow, output.width * 4) != 0 {
                    throw SnapError("Pixels differ on row \(y + 1)")
                }
            }
        }
    }
}

@main @MainActor final class ScrollWindowChecks: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 616, height: 450),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let viewport = NSImageView(frame: CGRect(origin: CGPoint(x: 20, y: 20), size: TestPage.viewport))
    private let status = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private lazy var vertical = NSButton(title: "Start Vertical", target: self, action: #selector(start(_:)))
    private lazy var horizontal = NSButton(title: "Start Horizontal", target: self, action: #selector(start(_:)))
    private lazy var cancel = NSButton(title: "Cancel Test", target: self, action: #selector(cancelTest))
    private lazy var verify = NSButton(title:"Run Both",target:self,action:#selector(verifyBoth))
    private var runningChecks = false
    private var pausedAt = 0
    private var resumed = false
    private var session: ScrollSession?
    private var changes: AnyCancellable?
    private var frame: CGImage?
    private var index = -1
    private var advanceAt: TimeInterval = 0
    private var sawHUD = false, sawPreview = false

    static func main() {
        let app = NSApplication.shared
        let delegate = ScrollWindowChecks()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        // Leave room below the sample for the landscape preview on laptop displays.
        if let visible = window.screen?.visibleFrame {
            let y = min(visible.maxY - window.frame.height - 12, visible.minY + 246)
            if y > window.frame.minY { window.setFrameOrigin(CGPoint(x: window.frame.minX, y: y)) }
        }
        let quit = NSButton(title: "Quit", target: self, action: #selector(quit))
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = .command
        for (button, x, width) in [(vertical, 13, 140), (horizontal, 153, 156), (verify, 307, 94), (cancel, 400, 116), (quit, 516, 87)] {
            button.frame = CGRect(x: x, y: 404, width: width, height: 34)
            window.contentView?.addSubview(button)
        }
        cancel.isEnabled = false
        status.frame = CGRect(x: 20, y: 377, width: 576, height: 21)
        status.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        hint.frame = CGRect(x: 20, y: 353, width: 576, height: 20)
        hint.textColor = .secondaryLabelColor
        viewport.imageScaling = .scaleAxesIndependently
        for view in [status, hint, viewport] { window.contentView?.addSubview(view) }
        let sample = try? TestPage(horizontal: false, scale: 2)
        if let first = sample?.frame(0) { display(first) }
        report("Scroll capture check", "Choose a direction. The sample scrolls automatically for about eight seconds.")
        window.makeKeyAndOrderFront(nil)
    }

    private func report(_ title: String, _ message: String, color: NSColor = .labelColor) {
        window.title = "Snaplet · " + title
        status.stringValue = title
        status.textColor = color
        hint.stringValue = message
    }

    private func display(_ image: CGImage) {
        viewport.image = NSImage(cgImage: image, size: viewport.bounds.size)
    }

    @objc private func verifyBoth() {
        guard session == nil else { return }
        runningChecks = true
        start(vertical)
    }

    @objc private func start(_ sender: NSButton) {
        guard session == nil, let screen = window.screen else { return }
        let selection = window.convertToScreen(viewport.convert(viewport.bounds, to: nil))
        guard screen.frame.contains(selection) else {
            report("Move the sample onto one display", "Keep the entire colored area on that display, then start again.")
            return
        }
        let page: TestPage
        do { page = try TestPage(horizontal: sender === horizontal, scale: Int(screen.backingScaleFactor)) }
        catch { report("FAIL", error.localizedDescription, color: .systemRed); return }
        let rect = CGRect(x: selection.minX - screen.frame.minX, y: screen.frame.maxY - selection.maxY,
                          width: selection.width, height: selection.height)
        let capture = ScrollSession(horizontal: page.horizontal)
        session = capture
        index = -1
        frame = nil
        sawHUD = false
        sawPreview = false
        pausedAt = 0
        resumed = false
        verify.isEnabled = false
        window.isMovable = false
        vertical.isEnabled = false
        horizontal.isEnabled = false
        cancel.isEnabled = true
        changes = capture.objectWillChange.sink { [weak self, weak capture] in
            DispatchQueue.main.async {
                guard let self, let capture, self.session === capture else { return }
                self.refresh(capture, page: page, selection: selection)
            }
        }
        capture.startForTesting(screen: screen, rect: rect, nextFrame: { [weak self] in
            self?.nextFrame(page)
        }, done: { [weak self] result in
            self?.complete(result, page: page)
        })
        refresh(capture, page: page, selection: selection)
    }

    private func nextFrame(_ page: TestPage) -> CGImage? {
        let now = ProcessInfo.processInfo.systemUptime
        // Repeat the final crop until the tester chooses Finish or Cancel.
        if index < 0 || (index + 1 < TestPage.frameCount && now >= advanceAt) {
            index += 1
            advanceAt = now + (runningChecks ? 0.12 : 0.60)
            frame = page.frame(index)
            if let frame { display(frame) }
        }
        return frame
    }

    private func refresh(_ capture: ScrollSession, page: TestPage, selection: CGRect) {
        if capture.overlayVisible && capture.controlsVisible && capture.selectionFrame == selection { sawHUD = true }
        let ready = capture.length == page.length
        if ready, let preview = capture.previewImage {
            // The scaled preview must cover the stitched page, within one rounded pixel.
            let error = abs(preview.width * page.image.height - preview.height * page.image.width)
            sawPreview = error <= max(page.image.width, page.image.height)
        }
        let state = capture.paused ? "Paused" : (ready ? "Ready" : "Running")
        let title = "\(page.direction) · \(state) · \(index + 1)/\(TestPage.frameCount) · \(capture.length) px"
        let help = ready ? "Inspect the preview, then click Finish in the floating controls."
                         : "Try Pause and Resume in the floating controls. Wait for Ready before clicking Finish."
        report(title, help)
        guard runningChecks, !capture.finishRequested else { return }
        if index >= 2, pausedAt == 0 {
            pausedAt = capture.length
            capture.togglePause()
            capture.togglePreview()
            Task { @MainActor [weak self,weak capture] in
                try? await Task.sleep(for:.milliseconds(480))
                guard let self, let capture, self.session === capture else { return }
                guard capture.length == self.pausedAt, capture.paused, capture.collapsed,
                      capture.overlayVisible, capture.controlsVisible else {
                    self.abort("Pause did not preserve the preview")
                    return
                }
                capture.togglePreview()
                capture.showingLatest = true
                capture.togglePause()
                self.resumed = true
            }
        } else if index >= 6 && capture.showingLatest {
            guard let image = capture.displayedImage, image.width == frame?.width,
                  image.height == frame?.height, capture.visibleFraction == 1 else {
                abort("Latest viewport lost its native size")
                return
            }
            capture.showingLatest = false
        } else if ready, resumed {
            capture.finish()
        } else if index == TestPage.frameCount - 1 && !ready && capture.warning {
            abort("The last test frame did not join")
        }
    }

    private func abort(_ reason:String) {
        session?.cancel()
        report("FAIL",reason,color:.systemRed)
    }

    private func complete(_ result: Result<CGImage?, Error>, page: TestPage) {
        guard let capture = session else { return }
        changes = nil
        session = nil
        frame = nil
        window.isMovable = true
        vertical.isEnabled = true
        horizontal.isEnabled = true
        cancel.isEnabled = false
        verify.isEnabled = true
        let both = runningChecks
        runningChecks = false
        do {
            guard !capture.overlayVisible && !capture.controlsVisible else { throw SnapError("Capture windows still visible") }
            guard let output = try result.get() else {
                report("Cancelled · \(page.direction)", "Capture windows closed. Choose either direction to run again.")
                return
            }
            try page.verify(output)
            guard sawHUD else { throw SnapError("Missing controls or incorrect selection frame") }
            guard sawPreview else { throw SnapError("Missing or incomplete stitched preview") }
            if both && !page.horizontal {
                runningChecks = true
                start(horizontal)
                return
            }
            let summary = both ? "PASS · Both axes · 26 frames · Pause, resume, collapse and zoom" :
                "PASS · \(page.direction) · \(output.width) × \(output.height) px"
            report(summary,
                   "All pixels match. Preview, selection and window cleanup passed.", color: .systemGreen)
        } catch { report("FAIL · \(page.direction)", error.localizedDescription, color: .systemRed) }
    }

    @objc private func cancelTest() { session?.cancel() }
    @objc private func quit() { NSApp.terminate(nil) }
    func windowWillClose(_ notification: Notification) { session?.cancel() }
    func applicationWillTerminate(_ notification: Notification) { session?.cancel() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
