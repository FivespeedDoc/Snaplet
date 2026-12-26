import AppKit
import Combine
import ScreenCaptureKit

// One fixed-size window displays native-pixel crops of this in-memory reference.
private struct FastPage {
    static let steps = 60
    let horizontal: Bool
    let width: Int
    let height: Int
    let image: CGImage
    var extent: Int { horizontal ? width : height }
    var length: Int { horizontal ? image.width : image.height }

    init(horizontal: Bool, pixels: CGSize) throws {
        self.horizontal = horizontal
        width = Int(pixels.width.rounded())
        height = Int(pixels.height.rounded())
        let w = horizontal ? width * 11 : width
        let h = horizontal ? height : height * 11
        guard let context = Images.bitmap(w, h) else { throw SnapError("Cannot allocate test image") }
        context.setFillColor(red: 0.94, green: 0.98, blue: 0.99, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let pitch = width / 48, lane = (horizontal ? height : width) / 4
        var seed: UInt32 = 7441
        // Four independently varying bars give every overlap distinct edges.
        for line in stride(from: 0, to: horizontal ? w : h, by: pitch) {
            for i in 0..<4 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let start = i * lane + pitch / 4, span = lane / 8 + Int(seed >> 8) % (lane * 3 / 4)
                let thick = pitch * 3 / 4
                context.setFillColor(red: 0.06, green: 0.15 + 0.08 * CGFloat(i), blue: 0.32, alpha: 1)
                context.fill(horizontal ? CGRect(x: line, y: start, width: thick, height: span)
                                        : CGRect(x: start, y: line, width: span, height: thick))
            }
        }
        guard let page = context.makeImage() else { throw SnapError("Cannot render test image") }
        image = page
    }

    func frame(_ step: Int) throws -> CGImage {
        let offset = step * (length - extent) / Self.steps
        let area = CGRect(x: horizontal ? offset : 0, y: horizontal ? 0 : offset, width: width, height: height)
        guard let crop = image.cropping(to: area) else { throw SnapError("Invalid source crop") }
        return crop
    }

    // Check every bar and seam, allowing color management to change the shades.
    func matches(_ output: CGImage) throws -> Bool {
        func mask(_ input: CGImage) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: input.width * input.height)
            try data.withUnsafeMutableBytes { buffer in
                guard let ctx = CGContext(data: buffer.baseAddress, width: input.width, height: input.height,
                                          bitsPerComponent: 8, bytesPerRow: input.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { throw SnapError("Cannot compare pixels") }
                ctx.draw(input, in: CGRect(x: 0, y: 0, width: input.width, height: input.height))
            }
            for i in data.indices { data[i] &= 0x80 }
            return data
        }
        return try mask(output) == mask(image)
    }
}

@main @MainActor final class FastScrollChecks: NSObject, NSApplicationDelegate {
    private let controls = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 752, height: 130),
                                    styleMask: [.titled], backing: .buffered, defer: false)
    private let sample = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 576, height: 312),
                                  styleMask: .borderless, backing: .buffered, defer: false)
    private let viewport = NSImageView()
    private let status = NSTextField(labelWithString: "Own window only · 30 Hz · 5 viewports/s")
    private let results = [NSTextField(wrappingLabelWithString: "Vertical"), NSTextField(wrappingLabelWithString: "Horizontal")]
    private lazy var run = NSButton(title: "Run Both", target: self, action: #selector(runBoth))
    private var session: ScrollSession?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func main() {
        let app = NSApplication.shared
        let delegate = FastScrollChecks()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controls.title = "Snaplet · Fast scrolling with SCStream"
        controls.center()
        status.frame = CGRect(x: 18, y: 90, width: 520, height: 22)
        status.font = .systemFont(ofSize: 15, weight: .semibold)
        run.frame = CGRect(x: 536, y: 84, width: 112, height: 34)
        let quit = NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.frame = CGRect(x: 650, y: 84, width: 88, height: 34)
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = .command
        for view in [status, run, quit] { controls.contentView?.addSubview(view) }
        for (i, label) in results.enumerated() {
            label.frame = CGRect(x: 18, y: 46 - i * 39, width: 716, height: 38)
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            controls.contentView?.addSubview(label)
        }
        sample.hasShadow = false
        sample.isOpaque = true
        sample.isMovable = false
        sample.animationBehavior = .none
        viewport.imageScaling = .scaleAxesIndependently
        sample.contentView = viewport
        controls.makeKeyAndOrderFront(nil)
    }

    @objc private func runBoth() {
        guard run.isEnabled, let screen = controls.screen else { return }
        run.isEnabled = false
        controls.isMovable = false
        let visible = screen.visibleFrame
        controls.setFrameOrigin(CGPoint(x: (visible.midX - controls.frame.width / 2).rounded(),
                                        y: visible.maxY - controls.frame.height - 12))
        sample.setFrameOrigin(CGPoint(x: (visible.midX - sample.frame.width / 2).rounded(),
                                      y: max(visible.minY, controls.frame.minY - sample.frame.height - 44)))
        sample.orderFront(nil)
        status.stringValue = "Running · SCStream · 30 Hz · 5 viewports/s"
        for label in results { label.stringValue = "Waiting…"; label.textColor = .labelColor }
        Task {
            var passed = true
            for (i, axis) in ["Vertical", "Horizontal"].enumerated() {
                let label = results[i]
                do {
                    let summary = try await check(horizontal: i == 1, axis: axis, label: label)
                    label.stringValue = "\(axis) PASS · \(summary)"
                    label.textColor = .systemGreen
                } catch {
                    passed = false
                    label.stringValue = "\(axis) FAIL · \(error.localizedDescription)"
                    label.textColor = .systemRed
                }
            }
            sample.orderOut(nil)
            status.stringValue = passed ? "PASS · Both axes · Dimensions and bar patterns match" : "FAIL · SCStream"
            controls.isMovable = true
            run.isEnabled = true
        }
    }

    private func check(horizontal: Bool, axis: String, label: NSTextField) async throws -> String {
        label.stringValue = "\(axis) · Waiting for the first window frame…"
        let page = try FastPage(horizontal: horizontal, pixels: viewport.convertToBacking(viewport.bounds).size)
        func show(_ step: Int) throws {
            viewport.image = NSImage(cgImage: try page.frame(step), size: viewport.bounds.size)
            viewport.displayIfNeeded()
        }
        try show(0)
        try await Task.sleep(for: .milliseconds(250))
        let own = try await SCShareableContent.currentProcess
        guard let screen = sample.screen, screen.frame.contains(sample.frame), sample.windowNumber > 0,
              let source = own.windows.first(where: {
                  $0.windowID == CGWindowID(sample.windowNumber) && $0.owningApplication?.processID == getpid()
              }) else { throw SnapError("Cannot share the test window on one display") }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let rect = CGRect(x: sample.frame.minX - screen.frame.minX, y: screen.frame.maxY - sample.frame.maxY,
                          width: sample.frame.width, height: sample.frame.height)
        let capture = ScrollSession(horizontal: horizontal)
        session = capture
        var outcome: Result<CGImage?, Error>?
        var length = 0, previews = 0
        // The preview coalesces accepted frames. Count its length changes separately.
        func countPreviews() {
            if capture.length > length { length = capture.length; previews += 1 }
        }
        let changes = capture.objectWillChange.sink { countPreviews() }
        defer {
            changes.cancel()
            if outcome == nil { capture.cancel() }
            session = nil
        }
        func wait(_ seconds: Double, while pending: () -> Bool) async throws {
            let deadline = now + seconds
            while outcome == nil && pending() && now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        }
        func requireStream() throws {
            if let outcome { _ = try outcome.get(); throw SnapError("Capture ended early") }
            guard capture.usingStream else { throw SnapError("SCStream is inactive") }
        }

        capture.startWindowTest(screen: screen, rect: rect, filter: filter, width: page.width, height: page.height) {
            outcome = $0
        }
        try await wait(8) { capture.length == 0 }
        try requireStream()
        guard capture.length == page.extent else { throw SnapError("Missing or incorrectly sized first frame") }
        // The paused session must not ingest a changed window. Resume with
        // the original frame and verify that the new stream actually starts.
        capture.togglePause()
        guard capture.paused, !capture.usingStream else { throw SnapError("Stream stayed active on pause") }
        try show(2)
        try await Task.sleep(for: .milliseconds(125))
        try show(0)
        try await Task.sleep(for: .milliseconds(125))
        guard capture.acceptedFrames == 1 else { throw SnapError("Window captured during pause") }
        capture.togglePause()
        try await wait(4) { !capture.usingStream }
        try requireStream()
        let start = now
        for step in 1...FastPage.steps {
            // Fixed deadlines keep the source independent of capture and stitching speed.
            let remaining = start + Double(step) / 30 - now
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
            try requireStream()
            try show(step)
            if step % 6 == 0 {
                countPreviews()
                label.stringValue = "\(axis) · \(step)/\(FastPage.steps) steps · \(capture.acceptedFrames) frames · \(previews) previews · \(length)/\(page.length) px"
            }
        }
        let elapsed = now - start
        try await wait(2) { capture.length < page.length }
        try requireStream()
        capture.finish()
        try await wait(8) { true }
        guard let outcome else { throw SnapError("Finish timed out") }
        guard let image = try outcome.get() else { throw SnapError("Capture cancelled") }
        countPreviews()
        let timing = String(format: "%.3f s scrolling · %.2f viewports/s · %.3f s through finish", elapsed, 10 / elapsed, now - start)
        let size = "\(image.width)×\(image.height) px (expected \(page.image.width)×\(page.image.height))"
        let summary = "\(capture.acceptedFrames) frames · \(previews) previews · \(size)\n\(timing)"
        guard image.width == page.image.width, image.height == page.image.height else { throw SnapError(summary) }
        guard try page.matches(image) else { throw SnapError("Pattern mismatch · \(summary)") }
        return summary
    }

    func applicationWillTerminate(_ notification: Notification) { session?.cancel() }
}
