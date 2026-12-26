import AppKit

/// Offscreen tests only. All frames are synthetic, with no screen or clipboard access.
/// Each number is the median of five timed rounds after one discarded warmup.
/// Matching uses precomputed signatures. Appending includes signature generation,
/// matching and cropping, and excludes the final merge and image encoding.
@main enum ScreenBench {
    static func page(cross: Int, extent: Int, noise: Bool, horizontal: Bool) -> CGImage {
        let context = Images.bitmap(cross, extent)!
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 0, y: 0, width: cross, height: extent))
        if noise {
            var state: UInt64 = 14_883
            for row in 0..<extent {
                let pixels = context.data!.advanced(by: row * context.bytesPerRow).assumingMemoryBound(to: UInt32.self)
                for column in 0..<cross {
                    state = 2_891_336_453 &+ 6_364_136_223_846_793_005 &* state
                    pixels[column] = UInt32(truncatingIfNeeded: state >> 32) | 0xff000000
                }
            }
        } else {
            for row in 0..<(extent / 35) {
                for column in 0..<(cross / 77) {
                    if row % 9 == 0 || (column > cross / 245 && column % 3 == 0) { continue }
                    let seed = row * 33 + column * 7
                    context.setFillColor(CGColor(gray: CGFloat(seed % 57) / 66, alpha: 1))
                    context.fill(CGRect(x: 19 + column * 77, y: row * 35 + seed % 7,
                                        width: 28 + seed % 43, height: 8 + seed % 18))
                }
            }
        }
        let image = context.makeImage()!
        guard horizontal else { return image }
        let rotated = Images.bitmap(extent, cross)!
        rotated.translateBy(x: CGFloat(extent), y: 0)
        rotated.rotate(by: .pi / 2)
        rotated.draw(image, in: CGRect(x: 0, y: 0, width: cross, height: extent))
        return rotated.makeImage()!
    }

    static func pixels(_ image: CGImage) -> Data {
        let bitmap = Images.bitmap(image.width, image.height)!
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return withExtendedLifetime(bitmap) {
            Data(bytes: bitmap.data!, count: bitmap.bytesPerRow * image.height)
        }
    }

    static func measure(_ name: String, count: Int, _ work: (Int) throws -> Int) rethrows {
        var check = 0
        var samples = [Double]()
        for run in 0...5 {
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 0..<count { check += try autoreleasepool { try work(i) } }
            let stop = DispatchTime.now().uptimeNanoseconds
            if run > 0 { samples.append(Double(stop - start) / Double(count) / 1e6) }
        }
        let median = String(format: "%.4f", samples.sorted()[2])
        let raw = samples.map { String(format: "%.4f", $0) }.joined(separator: ", ")
        print("\(name) | median \(median) ms | [\(raw)] | n=\(count) | checksum \(check)")
    }

    static func main() throws {
        let extent = 1600, cross = 2400, gap = 321
        print("Frame 2400 × 1600 px (vertical) or 1600 × 2400 px (horizontal), step \(gap) px")
        for noise in [false, true] {
            for horizontal in [false, true] {
                let source = page(cross: cross, extent: extent + gap * 2, noise: noise, horizontal: horizontal)
                let frames = (0..<3).map { index -> CGImage in
                    let rect = horizontal ? CGRect(x: index * gap, y: 0, width: extent, height: cross)
                                          : CGRect(x: 0, y: index * gap, width: cross, height: extent)
                    return source.cropping(to: rect)!
                }
                let signatures = try frames.map { try ScrollSignature(image: $0, horizontal: horizontal) }
                let label = "\(noise ? "noise" : "layout") \(horizontal ? "H" : "V")"
                func appendFrames() throws -> ScrollStrip {
                    let strip = ScrollStrip(horizontal: horizontal)
                    for frame in frames {
                        let accepted = try strip.append(frame)
                        precondition(accepted)
                    }
                    return strip
                }

                for i in 0...1 { precondition(signatures[i].advance(to: signatures[i + 1]) == gap) }
                let strip = try appendFrames()
                let result = try strip.result()
                precondition(strip.length == extent + 2 * gap)
                precondition(result.width == source.width && result.height == source.height)
                precondition(pixels(result) == pixels(source), "Changed pixels in \(label)")

                measure(label + " match", count: 35) { i in
                    signatures[i % 2].advance(to: signatures[i % 2 + 1]) ?? 0
                }
                try measure(label + " grayscale", count: 5) { i in
                    try ScrollSignature(image: frames[i % 3], horizontal: horizontal).lines
                }
                try measure(label + " append 3", count: 4) { _ in try appendFrames().length }
                #if !SNAPLET_101
                try measure(label + " append 3 with live preview", count: 4) { _ in
                    let live = ScrollStrip(horizontal:horizontal)
                    for frame in frames {
                        guard try live.append(frame), live.preview() != nil else {
                            preconditionFailure("No live thumbnail")
                        }
                    }
                    return live.length
                }
                #endif
                try measure(label + " merge", count: 3) { _ in try strip.result().width }
                if !noise && !horizontal {
                    #if !SNAPLET_101
                    let sampler = CaptureRaster.Sampler()
                    #endif
                    measure("color read", count: 4_000) { i in
                        let pixel = CGPoint(x: i % cross, y: i % extent)
                        #if SNAPLET_101
                        return CaptureRaster.hex(in: frames[0], at: pixel)?.count ?? 0
                        #else
                        return sampler.hex(in: frames[0], at: pixel)?.count ?? 0
                        #endif
                    }
                }
            }
        }
    }
}
