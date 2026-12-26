import Foundation
import Vision

enum CutoutTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func run() async throws {
        try testLabels()
        try testCompositing()
        try testParallelRowsAndPreview()
        let image = try spheres()
        let engine = CutoutEngine(image: image)
        let before = await engine.instance(at: .zero)
        precondition(before == nil)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.analyze()
        }
        do {
            _ = try await cancelled.value
            throw Failure("Cancelled analysis returned a result")
        } catch is CancellationError {}
        for invalid: IndexSet in [[], [0], [0, 1]] {
            do {
                _ = try await engine.render(invalid, cropped: false)
                throw Failure("Accepted an empty or background selection")
            } catch CutoutEngine.Failure.invalidSelection {}
        }
        let oversized = try bitmap(16_385, 2)
        do {
            _ = try await CutoutEngine(image: oversized.makeImage()!).analyze()
            throw Failure("Accepted oversized image")
        } catch CutoutEngine.Failure.tooLarge {}

        do {
            try await testVision(engine, image: image)
        } catch CutoutEngine.Failure.vision(let error) {
            let e = error as NSError
            guard ProcessInfo.processInfo.environment["SNAPLET_HEADLESS"] == "1", e.domain == VNErrorDomain,
                  (e.code == 9 && e.localizedDescription.contains("failed to load ANE model")) ||
                  (e.code == 8 && e.localizedDescription.contains("CVPixelBuffer")) else { throw error }
            print("SKIP Vision subject extraction (restricted host): \(e.localizedDescription)")
        }
    }

    private static func testLabels() throws {
        let labels = try buffer(5, 3, kCVPixelFormatType_OneComponent8) { bytes, stride in
            bytes.storeBytes(of: UInt8(2), toByteOffset: 1, as: UInt8.self)
            bytes.storeBytes(of: UInt8(7), toByteOffset: stride * 2 + 4, as: UInt8.self)
        }
        precondition(CutoutEngine.label(at: CGPoint(x: 0.3, y: 0.1), in: labels) == 2)
        precondition(CutoutEngine.label(at: CGPoint(x: 1, y: 1), in: labels) == 7)
        for p: CGPoint in [.zero, .init(x: 0.3, y: 0.9), .init(x: -1, y: 0), .init(x: 1.01, y: 1),
                           .init(x: CGFloat.nan, y: 0)] {
            precondition(CutoutEngine.label(at: p, in: labels) == nil)
        }
    }

    private static func testCompositing() throws {
        let mask = try buffer(11, 7, kCVPixelFormatType_OneComponent32Float) { bytes, stride in
            for y in 1...3 {
                let row = bytes.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
                for x in 3...7 { row[x] = x == 3 ? 0.5 : 1 }
                if y == 2 { row[5] = 0 }
                if y == 3 { row[3] = 0 }
            }
        }
        for bits in [8, 16, 32] {
            let ctx = try bitmap(11, 7, bits: bits)
            let color = CGColor(colorSpace: ctx.colorSpace!, components: [1, 0.5, 0, 0.5])!
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: 0, y: 0, width: 7, height: 7))
            let result = try CutoutEngine.composite(ctx.makeImage()!, mask: mask)
            let canvas = result.output(cropped: false)
            let crop = result.output(cropped: true)
            guard canvas.width == 11, canvas.height == 7, crop.width == 4, crop.height == 3,
                  result.bounds == CGRect(x: 3, y: 1, width: 4, height: 3),
                  canvas.colorSpace?.name == CGColorSpace.displayP3, canvas.bitsPerComponent == bits else {
                throw Failure("Incorrect cutout size, profile or depth for \(bits)-bit image")
            }
            let pixels = try bitmap(11, 7)
            pixels.draw(canvas, in: CGRect(x: 0, y: 0, width: 11, height: 7))
            let row = pixels.data!.advanced(by: pixels.bytesPerRow).assumingMemoryBound(to: SIMD4<UInt8>.self)
            guard row[2] == .zero, row[7] == .zero, (63...65).contains(row[3].w),
                  (127...129).contains(row[4].w), row[3].x == row[3].w, (31...33).contains(row[3].y) else {
                throw Failure("Soft mask failed to preserve source alpha or color at \(bits) bits")
            }
            if bits == 8 {
                let png = try Images.data(crop, format: .png)
                guard let decoded = Images.read(png), decoded.width == 4, decoded.height == 3 else {
                    throw Failure("PNG export changed the cutout dimensions")
                }
                let output = try bitmap(4, 3)
                output.draw(decoded, in: CGRect(x: 0, y: 0, width: 4, height: 3))
                // The soft left edge, interior hole and missing bottom corner must survive encoding.
                for y in 0..<3 {
                    let original = pixels.data!.advanced(by: (y + 1) * pixels.bytesPerRow + 3 * 4)
                    let saved = output.data!.advanced(by: y * output.bytesPerRow)
                    for x in 0..<4 {
                        let offset = x * 4 + 3
                        guard original.load(fromByteOffset: offset, as: UInt8.self) ==
                              saved.load(fromByteOffset: offset, as: UInt8.self) else {
                            throw Failure("PNG changed cutout alpha at (\(x), \(y))")
                        }
                    }
                }
            }
        }
        do {
            _ = try CutoutEngine.composite(bitmap(11, 7).makeImage()!, mask: mask)
            throw Failure("An invisible subject produced a cutout")
        } catch CutoutEngine.Failure.noSubject {}
    }

    // Odd dimensions exercise row padding, uneven worker ranges and empty rows.
    private static func testParallelRowsAndPreview() throws {
        let w = 1_203, h = 823
        let source = try bitmap(w, h)
        source.setFillColor(CGColor.white)
        source.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = source.makeImage() else { throw Failure("Missing test image") }
        let mask = try buffer(w, h, kCVPixelFormatType_OneComponent32Float) { bytes, stride in
            for y in 1..<(h - 1) {
                let row = bytes.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
                row[y + 3] = 0.5
                row[w - 2] = 1
            }
        }
        let result = try CutoutEngine.composite(image, mask: mask)
        guard result.bounds == CGRect(x: 4, y: 1, width: w - 5, height: h - 2), result.pixelAspect == 1 else {
            throw Failure("Lost a row or bounds while merging cutout strips")
        }
        let output = try bitmap(w, h)
        output.draw(result.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        for y in 1..<(h - 1) {
            let row = output.data!.advanced(by: y * output.bytesPerRow).assumingMemoryBound(to: SIMD4<UInt8>.self)
            guard row[y + 3] == .init(repeating: 128), row[y + 4] == .zero, row[w - 2] == .init(repeating: 255) else {
                throw Failure("Incorrect soft edge at row \(y)")
            }
        }
        let square = try buffer(64, 64, kCVPixelFormatType_OneComponent32Float) { bytes, stride in
            for y in 8..<56 {
                let row = bytes.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
                for x in 16..<48 { row[x] = 1 }
            }
        }
        let draft = try CutoutEngine.composite(image, mask: square, preview: true)
        guard draft.image.width == 64, draft.image.height == 64, draft.pixelAspect == CGFloat(w) / CGFloat(h),
              draft.trimmed.width == 32, draft.trimmed.height == 48,
              draft.image.colorSpace?.name == CGColorSpace.displayP3 else {
            throw Failure("Preview distorted a non-square image or changed its profile")
        }
        do {
            _ = try CutoutEngine.composite(image, mask: square)
            throw Failure("Accepted a draft mask for full-resolution output")
        } catch CutoutEngine.Failure.render {}
    }

    private static func testVision(_ engine: CutoutEngine, image: CGImage) async throws {
        let ids = try await engine.analyze()
        let first = await engine.instance(at: CGPoint(x: 0.25, y: 0.3))
        let second = await engine.instance(at: CGPoint(x: 0.75, y: 0.7))
        // Vision may group the two objects or assign either one the first index.
        guard !ids.contains(0), let id = first ?? second, ids.contains(id) else {
            throw Failure("Vision did not identify either synthetic sphere")
        }
        let full = try await engine.render(ids, cropped: false)
        let cached = try await engine.renderSelection(ids)
        let trimmed = try await engine.render(ids, cropped: true)
        guard cached.image === full, cached.trimmed === trimmed else {
            throw Failure("Changing crop re-rendered the same subjects")
        }
        let crop = try await engine.render([id], cropped: true)
        guard full.width == image.width, full.height == image.height,
              crop.width < image.width, crop.height < image.height else {
            throw Failure("Vision canvas and cropped output have unexpected dimensions")
        }
        do {
            _ = try await engine.render([ids.last! + 1], cropped: true)
            throw Failure("Accepted a nonexistent subject")
        } catch CutoutEngine.Failure.invalidSelection {}
    }

    // Two shaded spheres at different heights make an inverted hit-test easy to spot.
    private static func spheres() throws -> CGImage {
        let ctx = try bitmap(960, 720)
        ctx.setFillColor(CGColor.white)
        ctx.fill(CGRect(x: 0, y: 0, width: 960, height: 720))
        let objects: [(CGPoint, [CGFloat])] = [(CGPoint(x: 240, y: 504), [0.98, 0.26, 0.08]),
                                               (CGPoint(x: 720, y: 216), [0.06, 0.41, 0.92])]
        for (center, rgb) in objects {
            let colors = [CGColor.white, CGColor(colorSpace: ctx.colorSpace!, components: rgb + [1])!,
                          CGColor(colorSpace: ctx.colorSpace!, components: rgb.map { $0 * 0.35 } + [1])!]
            let gradient = CGGradient(colorsSpace: ctx.colorSpace!, colors: colors as CFArray,
                                      locations: [0, 0.32, 1])!
            ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: center.x - 60, y: center.y + 68),
                                   startRadius: 0, endCenter: center, endRadius: 168, options: [])
        }
        guard let image = ctx.makeImage() else { throw Failure("Missing cutout test image") }
        return image
    }

    private static func bitmap(_ width: Int, _ height: Int, bits: Int = 8) throws -> CGContext {
        let format: CGBitmapInfo = bits == 32 ? [.floatComponents, .byteOrder32Little] : (bits == 16 ? .byteOrder16Little : [])
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: bits,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | format.rawValue) else {
            throw Failure("Cannot create test bitmap")
        }
        return context
    }

    private static func buffer(_ w: Int, _ h: Int, _ format: OSType,
                               fill: (UnsafeMutableRawPointer, Int) -> Void) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, format, nil, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            throw Failure("Cannot allocate test mask")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let bytes = CVPixelBufferGetBaseAddress(pixelBuffer)!
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        memset(bytes, 0, stride * h)
        fill(bytes, stride)
        return pixelBuffer
    }
}
