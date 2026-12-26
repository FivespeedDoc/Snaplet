import AppKit
import ImageIO
import Metal
import QuartzCore
import ScreenCaptureKit

// Only this process's synthetic Metal window is eligible. No display capture,
// external windows, audio, permission requests or saved screenshot files.
@main @MainActor final class HDRWindowChecks: NSObject, NSApplicationDelegate {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 812, height: 388),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let layer = CAMetalLayer()
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    static func main() {
        let app = NSApplication.shared
        let delegate = HDRWindowChecks()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Snaplet · HDR window test"
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .windowBackgroundColor
        window.center()
        window.makeKeyAndOrderFront(nil)
        Task {
            do {
                try showPattern()
                try await Task.sleep(for: .milliseconds(1200))
                let text = try await capture()
                report(text)
            } catch { report("FAIL · " + error.localizedDescription) }
        }
    }

    private func showPattern() throws {
        guard let view = window.contentView, let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer() else {
            throw Failure("Metal is unavailable.")
        }
        let width = 256, height = 128
        let stride = width * MemoryLayout<SIMD4<Float16>>.stride
        layer.device = device
        layer.pixelFormat = .rgba16Float
        layer.colorspace = linear
        layer.wantsExtendedDynamicRangeContent = true
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.frame = view.bounds
        layer.drawableSize = CGSize(width: width, height: height)
        view.wantsLayer = true
        view.layer?.addSublayer(layer)
        CATransaction.flush()

        guard let drawable = layer.nextDrawable(),
              let buffer = device.makeBuffer(length: stride * height, options: .storageModeShared),
              let blit = command.makeBlitCommandEncoder() else { throw Failure("No EDR drawable.") }
        let pixels = buffer.contents().bindMemory(to: SIMD4<Float16>.self, capacity: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var level: Float16 = 0.18
                if (40..<88).contains(y) {
                    if (40..<88).contains(x) { level = 1 }
                    if (168..<216).contains(x) { level = 4 }
                }
                pixels[y * width + x] = SIMD4(level, level, level, 1)
            }
        }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: drawable.texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        command.present(drawable)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
    }

    private func capture() async throws -> String {
        let own = try await SCShareableContent.currentProcess
        guard window.windowNumber > 0, let screen = window.screen, let source = own.windows.first(where: {
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == getpid()
        }) else { throw Failure("The current process cannot share its test window.") }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let points = filter.contentRect.isEmpty ? source.frame.size : filter.contentRect.size
        let scale = filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : screen.backingScaleFactor
        let width = Int((points.width * scale).rounded()), height = Int((points.height * scale).rounded())
        let current = screen.maximumExtendedDynamicRangeColorComponentValue
        let possible = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        var results = ["Metal RGBA16F · linear P3 · white 1.00 / highlight 4.00 · screen EDR \(n(current)) / \(n(possible))"]
        do {
            let config = SCStreamConfiguration(preset: .captureHDRScreenshotCanonicalDisplay)
            config.width = width
            config.height = height
            config.captureResolution = .best
            config.capturesAudio = false
            config.captureMicrophone = false
            config.includeChildWindows = false
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            config.backgroundColor = CGColor.clear
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            results.append(describe(image, api: "captureImage · canonical preset"))
        } catch { results.append("captureImage · FAIL · " + error.localizedDescription) }
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            do {
                let config = SCScreenshotConfiguration()
                config.width = width
                config.height = height
                config.displayIntent = .canonical
                config.dynamicRange = .hdr
                config.includeChildWindows = false
                config.showsCursor = false
                config.ignoreShadows = true
                config.ignoreClipping = true
                let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
                if let image = output.hdrImage {
                    results.append(describe(image, api: "Comparison only · captureScreenshot · canonical HDR"))
                } else {
                    results.append("Comparison only · captureScreenshot returned no HDR image")
                }
            } catch { results.append("Comparison only · captureScreenshot · error · " + error.localizedDescription) }
        }
        #endif
        return results.joined(separator: "\n\n")
    }

    private func describe(_ image: CGImage, api: String) -> String {
        let space = image.colorSpace?.name as? String ?? "unnamed"
        var lines = ["\(api) · \(image.width)×\(image.height) · \(image.bitsPerComponent)b · \(space)"]
        do {
            let white = try sample(image, at: 0.25), bright = try sample(image, at: 0.75)
            let status = abs(white - 1) < 0.12 && abs(bright - 4) < 0.4 ? "PASS" : "CHECK"
            var details = "\(status) input · white \(n(white)) · highlight \(n(bright)) · headroom \(n(image.contentHeadroom))"
            #if compiler(>=6.2)
            if #available(macOS 26, *) { details += " · measured \(n(image.calculatedContentHeadroom))" }
            #endif
            lines.append(details)
            lines.append(roundTrip(image, name: "Full", at: 0.75))
            // Keep the bright patch and some gray surround, excluding the white patch.
            let area = CGRect(x: image.width * 9 / 16, y: image.height / 5,
                              width: image.width * 3 / 8, height: image.height * 3 / 5)
            var darkArea = area
            darkArea.origin.x = CGFloat(image.width / 16)
            guard let crop = CaptureRaster.crop(image, to: area),
                  let dim = CaptureRaster.crop(image, to: darkArea) else { throw Failure("Crop failed.") }
            lines.append(roundTrip(crop, name: "Crop", at: 0.5))
            let plain = try StillImage(dim)
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                lines.append("SDR crop · stride \(dim.bytesPerRow) · calculated \(n(dim.calculatedContentHeadroom)) · HEIC \(plain.heic != nil) · failed \(plain.hdrFailed)")
            }
            #endif
            let info: CGBitmapInfo = [.floatComponents, .byteOrder32Little,
                                      CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
            if let context = CGContext(data:nil,width:dim.width,height:dim.height,bitsPerComponent:32,bytesPerRow:0,space:linear,bitmapInfo:info.rawValue) {
                context.setBlendMode(.copy)
                _ = context.setEDRTargetHeadroom(0)
                context.draw(dim,in:CGRect(x:0,y:0,width:dim.width,height:dim.height))
                let data=context.data!.assumingMemoryBound(to:SIMD4<Float>.self)
                var peak:Float=0, hits=0, maximumRun=0
                for y in 0..<dim.height {
                    var run=0
                    for x in 0..<dim.width {
                        let v=data[y * context.bytesPerRow/16+x].x
                        peak=max(peak,v)
                        if v>1.01 { hits+=1; run+=1; maximumRun=max(maximumRun,run) } else { run=0 }
                    }
                }
                lines.append("SDR crop · linear peak \(n(peak)) · above 1.01 \(hits) · row run \(maximumRun)")
            }
            guard !plain.hdrFailed, plain.heic == nil, try plain.shot().suffix == "png" else {
                throw Failure("An SDR crop changed format")
            }
            lines.append("PASS selection excluding highlights · ordinary PNG history")
        } catch { lines.append("FAIL · " + error.localizedDescription) }
        return lines.joined(separator: "\n")
    }

    private func roundTrip(_ image: CGImage, name: String, at x: Double) -> String {
        let label = "\(name) \(image.width)×\(image.height)"
        do {
            let input = try sample(image, at: x)
            let shot = try StillImage(image).shot()
            guard shot.isHDR else { throw Failure("No gain map in captured image") }
            let data = try shot.export(.heic)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let base = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let restored = GainMap.readHDR(data) else { throw Failure("Missing ISO map or HDR rendition.") }
            let sdr = try sample(base, at: x), hdr = try sample(restored, at: x)
            let ok = input > 1.01 && base.contentHeadroom <= 1 && sdr <= 1.01 &&
                restored.width == image.width && restored.height == image.height &&
                restored.contentHeadroom > 1 && hdr > 1.01 && abs(hdr - input) <= 0.1 * input
            return "\(ok ? "PASS" : "FAIL") \(label) · ISO · in \(n(input)) · SDR \(n(sdr)) · HDR \(n(hdr)) · headroom \(n(restored.contentHeadroom))"
        } catch GainMap.Failure.noHighlights { return "SDR  \(label) · no EDR pixels above white" }
        catch { return "FAIL \(label) · " + error.localizedDescription }
    }

    // Read linear light with tone mapping disabled, independently of the screen.
    private func sample(_ image: CGImage, at x: Double) throws -> Float {
        let point = CGRect(x: Int(Double(image.width) * x), y: image.height / 2, width: 1, height: 1)
        let info: CGBitmapInfo = [.floatComponents, .byteOrder32Little,
                                  CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
        guard let pixel = image.cropping(to: point),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 0,
                                      space: linear, bitmapInfo: info.rawValue) else { throw Failure("Pixel unavailable.") }
        context.setBlendMode(.copy)
        _ = context.setEDRTargetHeadroom(0)
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let red = context.data?.load(as: Float.self) else { throw Failure("Pixel read failed.") }
        return red
    }

    private func n<T: BinaryFloatingPoint>(_ number: T) -> String { String(format: "%.3f", Double(number)) }

    private func report(_ text: String) {
        layer.removeFromSuperlayer()
        let label = NSTextField(wrappingLabelWithString: text + "\n\nOwn test window only · no audio · memory only")
        label.frame = CGRect(x: 20, y: 50, width: 772, height: 314)
        label.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        label.isSelectable = true
        window.contentView?.addSubview(label)
        let quit = NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        quit.keyEquivalent = "\r"
        quit.frame = CGRect(x: 686, y: 10, width: 106, height: 32)
        window.contentView?.addSubview(quit)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
