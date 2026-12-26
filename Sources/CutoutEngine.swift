import Foundation
import os
import Vision

/// One analysis per upright source image. Vision and full-size bitmap work stay on this actor.
actor CutoutEngine {
    enum Failure: LocalizedError {
        case tooLarge, noSubject, invalidSelection, render
        case vision(Error)

        var errorDescription: String? {
            switch self {
            case .tooLarge:
                return L("图片超过 6400 万像素或单边超过 16384 像素，请先裁剪再抠图。",
                         "The image exceeds 64 megapixels or 16,384 pixels on one side. Crop it first.")
            case .noSubject:
                return L("未找到可分离的主体。请试试主体与背景更分明的图片。",
                         "No subject found. Try an image with a clearer separation between subject and background.")
            case .invalidSelection:
                return L("请选择图片中的主体。", "Select a subject in the image.")
            case .vision:
                return L("系统无法分析这张图片，请稍后重试或换一张图片。",
                         "Vision couldn’t analyze this image. Try again later or choose another image.")
            case .render:
                return L("无法生成透明图片，请先裁剪再试。", "Couldn’t create the transparent image. Try cropping it first.")
            }
        }
    }

    private let image: CGImage
    nonisolated let usesPreview: Bool
    private var analysis: (handler: VNImageRequestHandler, observation: VNInstanceMaskObservation)?
    private var last: (instances: IndexSet, result: Selection)?

    init(image: CGImage) {
        self.image = image
        usesPreview = image.width * image.height >= 2_000_000
    }

    // Start at most once, and only while the user is choosing a cutout source.
    // A direct cutout already initializes Vision and never waits for a warm-up.
    private static let started = OSAllocatedUnfairLock(initialState: false)
    static func prepare() async {
        guard !Task.isCancelled, started.withLock({ started in
            defer { started = true }
            return !started
        }) else { return }
        autoreleasepool {
            guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: 192, height: 192, bitsPerComponent: 8,
                    bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.setFillColor(CGColor.white)
            context.fill(CGRect(x: 0, y: 0, width: 192, height: 192))
            context.setFillColor(CGColor(srgbRed: 0.98, green: 0.26, blue: 0.08, alpha: 1))
            context.fillEllipse(in: CGRect(x: 32, y: 32, width: 128, height: 128))
            guard let sample = context.makeImage(), !Task.isCancelled else { return }
            let handler = VNImageRequestHandler(cgImage: sample, options: [:])
            let request = VNGenerateForegroundInstanceMaskRequest()
            guard (try? handler.perform([request])) != nil, !Task.isCancelled,
                  let result = request.results?.first, !result.allInstances.isEmpty else { return }
            _ = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
        }
    }

    // Only cancel() may run concurrently with perform(). All other access stays on the actor.
    private struct Cancellation: @unchecked Sendable {
        let request: VNRequest
        func cancel() { request.cancel() }
    }

    func analyze() async throws -> IndexSet {
        try Task.checkCancellation()
        if let analysis { return analysis.observation.allInstances }
        guard image.width > 0, image.height > 0, max(image.width, image.height) <= 16_384,
              image.width <= 64_000_000 / image.height else { throw Failure.tooLarge }
        Self.started.withLock { $0 = true }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        let cancellation = Cancellation(request: request)
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try autoreleasepool { try handler.perform([request]) }
            } onCancel: {
                cancellation.cancel()
            }
        } catch {
            try Task.checkCancellation()
            throw Failure.vision(error)
        }
        try Task.checkCancellation()
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw Failure.noSubject
        }
        analysis = (handler, observation)
        return observation.allInstances
    }

    func render(_ instances: IndexSet, cropped: Bool) async throws -> CGImage {
        try await renderSelection(instances).output(cropped: cropped)
    }

    // Preview only. Reuse the observation, without running another model or
    // replacing the full-size image used by renderSelection and every export.
    func preview(_ instances: IndexSet) -> Selection? {
        guard !Task.isCancelled, let analysis, usesPreview,
              !instances.isEmpty, instances.isSubset(of: analysis.observation.allInstances),
              last?.instances != instances else { return nil }
        return autoreleasepool {
            guard let mask = try? analysis.observation.generateMask(forInstances: instances),
                  CVPixelBufferGetWidth(mask) * CVPixelBufferGetHeight(mask) < image.width * image.height else { return nil }
            return try? Self.composite(image, mask: mask, preview: true)
        }
    }

    func renderSelection(_ instances: IndexSet) async throws -> Selection {
        try Task.checkCancellation()
        guard !instances.isEmpty, !instances.contains(0) else { throw Failure.invalidSelection }
        if let last, last.instances == instances { return last.result }
        if analysis == nil { _ = try await analyze() }
        guard let analysis, instances.isSubset(of: analysis.observation.allInstances) else {
            throw Failure.invalidSelection
        }
        last = nil
        let result = try autoreleasepool {
            let mask: CVPixelBuffer
            do {
                mask = try analysis.observation.generateScaledMaskForImage(forInstances: instances, from: analysis.handler)
            } catch {
                try Task.checkCancellation()
                throw Failure.vision(error)
            }
            try Task.checkCancellation()
            return try Self.composite(image, mask: mask)
        }
        try Task.checkCancellation()
        last = (instances, result)
        return result
    }

    /// Normalized coordinates in the original canvas, with (0, 0) at the top left.
    func instance(at point: CGPoint) -> Int? {
        guard let observation = analysis?.observation,
              let label = Self.label(at: point, in: observation.instanceMask),
              observation.allInstances.contains(label) else { return nil }
        return label
    }

    static func label(at point: CGPoint, in mask: CVPixelBuffer) -> Int? {
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask)
        guard (0...1).contains(point.x), (0...1).contains(point.y), w > 0, h > 0,
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let x = min(w - 1, Int(point.x * CGFloat(w))), y = min(h - 1, Int(point.y * CGFloat(h)))
        let label = data.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(mask) + x, as: UInt8.self)
        return label == 0 ? nil : Int(label)
    }

    struct Selection {
        let image: CGImage
        let bounds: CGRect
        let trimmed: CGImage
        // Vision's analysis mask can be square even for a rectangular image.
        let pixelAspect: CGFloat

        func output(cropped: Bool) -> CGImage { cropped ? trimmed : image }
    }

    // Use Vision's soft mask on the source pixels. Its precomposited image is SDR.
    // Preserve the RGB profile and multiply existing premultiplied color and alpha together.
    static func composite(_ source: CGImage, mask: CVPixelBuffer, preview: Bool = false) throws -> Selection {
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask)
        guard preview || (source.width == w && source.height == h),
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent32Float else {
            throw Failure.render
        }
        let rgb = source.colorSpace?.model == .rgb ? source.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)
        let isFloat = source.bitmapInfo.contains(.floatComponents)
        let bits = isFloat ? 32 : (source.bitsPerComponent > 8 ? 16 : 8)
        let format: CGBitmapInfo = isFloat ? [.floatComponents, .byteOrder32Little] : (bits == 16 ? .byteOrder16Little : [])
        guard let rgb, let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: bits,
            bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | format.rawValue),
            let pixels = bitmap.data else { throw Failure.render }
        bitmap.setBlendMode(.copy)
        if preview { bitmap.interpolationQuality = .low }
        bitmap.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        try Task.checkCancellation()
        guard CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { throw Failure.render }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let weights = CVPixelBufferGetBaseAddress(mask) else { throw Failure.render }
        let maskStride = CVPixelBufferGetBytesPerRow(mask)

        // Each worker writes only its own complete rows and reads a locked mask.
        // concurrentPerform joins all workers before either buffer can be released.
        nonisolated(unsafe) let maskBase = weights
        nonisolated(unsafe) let pixelBase = pixels
        let outputStride = bitmap.bytesPerRow
        func apply<T: SIMDScalar & Numeric & Sendable>(_ type: T.Type,
            scale: @Sendable (SIMD4<T>, Float) -> SIMD4<T>) throws -> CGRect {
            let bounds = OSAllocatedUnfairLock(initialState: CGRect.null)
            let batch = max(1, 8_388_608 / w)
            for start in stride(from: 0, to: h, by: batch) {
                try Task.checkCancellation()
                let rows = min(batch, h - start)
                let count = max(1, min(16, rows * w / 240_000))
                DispatchQueue.concurrentPerform(iterations: count) { index in
                    var left = w, top = h, right = -1, bottom = -1
                    let first = start + rows * index / count
                    let end = start + rows * (index + 1) / count
                    for y in first..<end {
                        let alpha = maskBase.advanced(by: y * maskStride).assumingMemoryBound(to: Float.self)
                        let row = pixelBase.advanced(by: y * outputStride).assumingMemoryBound(to: SIMD4<T>.self)
                        for x in 0..<w {
                            let weight = alpha[x]
                            guard weight > 0 else { row[x] = .init(repeating: 0); continue }
                            if weight < 1 { row[x] = scale(row[x], weight) }
                            guard row[x].w != 0 else { continue }
                            left = min(left, x)
                            right = max(right, x)
                            top = min(top, y)
                            bottom = y
                        }
                    }
                    guard right >= left else { return }
                    let rect = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
                    bounds.withLock { $0 = $0.union(rect) }
                }
            }
            try Task.checkCancellation()
            let result = bounds.withLock { $0 }
            guard !result.isNull else { throw Failure.noSubject }
            return result
        }

        let bounds: CGRect
        switch bits {
        case 8:
            bounds = try apply(UInt8.self) { SIMD4<UInt8>((SIMD4<Float>($0) * $1).rounded(.toNearestOrAwayFromZero)) }
        case 16:
            bounds = try apply(UInt16.self) { SIMD4<UInt16>((SIMD4<Float>($0) * $1).rounded(.toNearestOrAwayFromZero)) }
        default:
            bounds = try apply(Float.self) { $0 * $1 }
        }
        guard let image = bitmap.makeImage(), let trimmed = image.cropping(to: bounds) else { throw Failure.render }
        let aspect = CGFloat(source.width * h) / CGFloat(source.height * w)
        return Selection(image: image, bounds: bounds, trimmed: trimmed, pixelAspect: aspect)
    }
}
