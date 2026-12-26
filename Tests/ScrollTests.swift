import AppKit

enum ScrollTests {
    private static let extent = 512
    private static let cross = 336

    @MainActor static func run() throws {
        try check(ScrollStream.rate(width: 2100, height: 2000) == 60 &&
                  ScrollStream.rate(width: 2101, height: 2000) == 30, "Unexpected frame rate at the pixel limit")
        try check(ScrollStream.capacity(width: 1920, height: 1080) == 5 &&
                  ScrollStream.capacity(width: 2048, height: 2048) == 3 &&
                  ScrollStream.capacity(width: 2048, height: 2049) == 2 &&
                  ScrollStream.capacity(width: 7680, height: 4320) == 1, "Unexpected stream queue capacity")
        try checkLanguageSwitch()
        try checkRowScoring()
        for horizontal in [false, true] {
            try checkFastScroll(horizontal: horizontal)
            try checkScaledPreview(horizontal: horizontal)
            let page = makePage(horizontal: horizontal)
            for sticky in [false, true] {
                let strip = ScrollStrip(horizontal: horizontal)
                try check(strip.preview() == nil, "Unexpected preview before capture")
                let offsets = [0, 1, 5, 39, 146, 311, 430, 503, 676, 927]
                for offset in offsets {
                    let source = frame(page, at: offset, horizontal: horizontal)
                    let next = sticky ? toolbar(source, horizontal: horizontal) : source
                    let accepted = try strip.append(next)
                    try check(accepted && !strip.unchanged && strip.length == extent + offset,
                              "Mismatch at offset \(offset), horizontal=\(horizontal), sticky=\(sticky), length=\(strip.length)")
                    if [0, 1, 39, 430, 927].contains(offset) {
                        let whole = frame(page, at: 0, horizontal: horizontal, count: strip.length)
                        let expected = sticky ? toolbar(whole, horizontal: horizontal) : whole
                        try check(strip.preview().map { samePixels($0, expected) } == true,
                                  "Preview seam or stale toolbar at \(offset), horizontal=\(horizontal), sticky=\(sticky)")
                    }
                    let repeated = try strip.append(next)
                    try check(!repeated && strip.unchanged && strip.length == extent + offset, "Duplicate appended at \(offset)")
                }
                let output = try strip.result()
                let original = frame(page, at: 0, horizontal: horizontal, count: strip.length)
                let expected = sticky ? toolbar(original, horizontal: horizontal) : original
                try check(samePixels(output, expected), "Missing, repeated or reversed pixels across a seam")
            }
            let strip = ScrollStrip(horizontal: horizontal)
            _ = try strip.append(frame(page, at: 120, horizontal: horizontal))
            // 570 shares only a single label with the previous viewport.
            // A short overlap with no second independent anchor is unsafe.
            for offset in [120, 79, 570, 865] {
                let accepted = try strip.append(frame(page, at: offset, horizontal: horizontal))
                try check(!accepted && strip.length == extent, "Wrong direction, duplicate or jump accepted, offset \(offset)")
                try check(strip.unchanged == (offset == 120), "Misclassified stationary frame at \(offset)")
            }
            let resumed = try strip.append(frame(page, at: 197, horizontal: horizontal))
            try check(resumed && strip.length == extent + 77, "Rejected frame damaged the last good anchor")
            var changedSize = false
            do { _ = try strip.append(frame(page, at: 235, horizontal: horizontal, count: extent - 1)) }
            catch { changedSize = true }
            try check(changedSize && !strip.unchanged && strip.length == extent + 77, "Size change was accepted")

            for (style, expected) in [(Style.blank, nil), (.periodic, nil), (.sparse, 71)] {
                let sample = makePage(horizontal: horizontal, style: style)
                let first = try ScrollSignature(image: frame(sample, at: 0, horizontal: horizontal), horizontal: horizontal)
                let last = try ScrollSignature(image: frame(sample, at: 71, horizontal: horizontal), horizontal: horizontal)
                let movement = first.advance(to: last)
                try check(movement == expected, "\(style) yielded \(String(describing: movement))")
            }
        }
    }

    private static func checkFastScroll(horizontal: Bool) throws {
        let length = 2200, width = horizontal ? length : 128, height = horizontal ? 128 : length
        var seed: UInt32 = 149
        let gray = (0..<(width * height)).map { _ -> UInt8 in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(seed >> 24)
        }
        let page = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                           provider: CGDataProvider(data: Data(gray) as CFData)!, decode: nil,
                           shouldInterpolate: false, intent: .defaultIntent)!
        func crop(_ offset: Int, _ count: Int = extent) -> CGImage {
            frame(page, at: offset, horizontal: horizontal, count: count)
        }
        func streamFrame(_ image: CGImage) -> CGImage {
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context.makeImage()!
        }
        // 15% then 10% overlap of the moving area, followed by one-pixel
        // corrections and another large jump. Keep the same strip throughout.
        for sticky in [false, true] {
            let strip = ScrollStrip(horizontal: horizontal)
            let first = sticky ? 350 : 435, step = sticky ? 370 : 460
            let second = first + step, last = second + 72 + step
            let offsets = [0, first, second] + (1...72).map { second + $0 } + [last]
            for offset in offsets {
                let source = crop(offset)
                let accepted = try strip.append(streamFrame(sticky ? toolbar(source, horizontal: horizontal) : source))
                try check(accepted && strip.length == extent + offset, "Lost fast scroll at \(offset), sticky=\(sticky)")
                if [first, second, second + 32, second + 70, last].contains(offset) {
                    let whole = crop(0, strip.length)
                    let expected = sticky ? toolbar(whole, horizontal: horizontal) : whole
                    try check(strip.preview().map { samePixels($0, expected) } == true, "Fast preview seam at \(offset)")
                    try check(samePixels(try strip.result(), expected), "Fast capture seam at \(offset)")
                }
            }
        }
        let strip = ScrollStrip(horizontal: horizontal)
        _ = try strip.append(crop(460))
        for offset in [0, 947, 1350] {
            try check(try !strip.append(crop(offset)) && strip.length == extent, "Reverse, too little or no overlap accepted")
        }
        // The entire 52-line overlap appears twice in the first frame. It
        // matches perfectly, but neither end identifies a unique position.
        let repeated = try Images.combined([crop(0, 128), crop(460, 52), crop(180, extent - 180)], horizontal: horizontal)
        let ambiguous = ScrollStrip(horizontal: horizontal)
        _ = try ambiguous.append(repeated)
        try check(try !ambiguous.append(crop(460)), "Ambiguous repeated detail accepted")
    }

    private static func checkScaledPreview(horizontal: Bool) throws {
        let width = 840, length = 5696, band = 32
        let context = Images.bitmap(horizontal ? length : width, horizontal ? width : length)!
        func shade(_ row: Int) -> Int { (row / band * 79 + 23) % 256 }
        for row in stride(from: 0, to: length, by: band) {
            let value = CGFloat(shade(row)) / 255
            context.setFillColor(CGColor(srgbRed: value, green: value, blue: value, alpha: 1))
            context.fill(horizontal ? CGRect(x: row, y: 0, width: band, height: width)
                                    : CGRect(x: 0, y: length - row - band, width: width, height: band))
        }
        let page = context.makeImage()!
        let strip = ScrollStrip(horizontal: horizontal)
        // Include tiny advances and skip previews across the length limit.
        let offsets = [0, 1, 2, 3, 4] + Array(stride(from: 192, through: length - extent, by: 192))
        for offset in offsets {
            let source = frame(page, at: offset, horizontal: horizontal)
            try check(try strip.append(toolbar(source, horizontal: horizontal)), "Rejected scaled preview frame at \(offset)")
            guard [0, 1, 4, 192, 4416, 4992, 5184].contains(offset) else { continue }
            guard let image = strip.preview() else { throw SnapError("Missing scaled preview") }
            let breadth = horizontal ? image.height : image.width
            let span = horizontal ? image.width : image.height
            let scale = Double(breadth) / Double(width)
            try check(breadth <= 420 && span <= 2560 && abs(Double(span) - Double(strip.length) * scale) <= 0.5,
                      "Unexpected preview size \(image.width) × \(image.height)")
            let bitmap = Images.bitmap(image.width, image.height)!
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let pixels = bitmap.data!.assumingMemoryBound(to: UInt8.self)
            for row in stride(from: 2 * band + band / 2, to: strip.length - 48, by: band) {
                let index = Int(Double(row) * scale) * (horizontal ? 4 : bitmap.bytesPerRow)
                try check(abs(Int(pixels[index]) - shade(row)) <= 2, "Incorrect preview band at \(row), offset \(offset)")
            }
            withExtendedLifetime(bitmap) {}
        }
    }

    @MainActor private static func checkLanguageSwitch() throws {
        let original = L10n.english
        defer { L10n.apply(original ? .english : .chinese) }
        let session = ScrollSession(horizontal: false)
        L10n.apply(.english)
        try check(session.label == "Live Preview" && session.pixelSize == "Preparing…", "Unexpected initial status")
        session.finish()
        try check(!session.finishRequested, "Empty capture finished")
        let frame = Images.bitmap(120,100)!.makeImage()!
        session.seedForTesting(frame)
        try check(session.pixelSize == "120 × 100 px" && session.length == 100, "Unexpected preview dimensions")
        session.togglePreview()
        try check(session.collapsed && session.previewImage != nil, "Folding lost the preview")
        session.togglePreview()
        session.togglePause()
        try check(session.label == "Paused", "Pause status was not localized")
        L10n.apply(.chinese)
        try check(session.label == "已暂停" && session.paused, "Changing language altered pause state")
        session.togglePause()
        try check(session.label == "向下滚动" && !session.collapsed, "Unexpected status after resume")
        session.finish()
        try check(session.label == "正在合并…", "Missing stitching status")
        L10n.apply(.english)
        try check(session.label == "Stitching…" && session.finishRequested, "Stitching status was not localized")
    }

    /// At native 64-sample width, the four outer columns must be ignored.
    /// An interior black-to-white change costs 48, so one stays below the
    /// 60-point edge threshold and two exceed it on every overlapping row.
    private static func checkRowScoring() throws {
        let height = 227, step = 71
        var seed: UInt32 = 89
        let page: [UInt8] = (0..<(height + step) * 64).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(seed >> 24)
        }
        func sample(offset: Int, outliers: Int) throws -> ScrollSignature {
            var pixels = Array(page[(offset * 64)..<((offset + height) * 64)])
            for row in 0..<height {
                let base = row * 64
                for x in [0, 1, 62, 63] { pixels[base + x] = offset == 0 ? 0 : 255 }
                pixels[base + 12] = outliers > 0 ? 255 : 0
                pixels[base + 17] = outliers > 1 ? 255 : 0
            }
            let image = CGImage(width: 64, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 64,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                                shouldInterpolate: false, intent: .defaultIntent)!
            return try ScrollSignature(image: image, horizontal: false)
        }
        let anchor = try sample(offset: 0, outliers: 0)
        try check(anchor.advance(to: sample(offset: step, outliers: 1)) == step, "Single outlier rejected")
        try check(anchor.advance(to: sample(offset: step, outliers: 2)) == nil, "Unaligned edges accepted")
    }

    private enum Style { case mixed, blank, periodic, sparse }

    /// Test only synthetic artwork. Long white gaps, repeated labels with varying
    /// IDs, diagrams and fixed bars exercise different matching failure modes.
    private static func makePage(horizontal: Bool, style: Style = .mixed) -> CGImage {
        let length = 1600
        let context = Images.bitmap(cross, length)!
        context.setFillColor(CGColor.white)
        context.fill(CGRect(x: 0, y: 0, width: cross, height: length))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for index in 0..<40 {
            let row = 10 + index * 41
            switch style {
            case .blank: continue
            case .periodic:
                context.setFillColor(CGColor(gray: 0.24, alpha: 1))
                context.fill(CGRect(x: 12, y: length - row - 15, width: 280, height: 15))
            case .sparse, .mixed:
                if style == .sparse && index != 4 { continue }
                if [2, 3, 8, 9, 17, 18, 19, 29].contains(index) { continue }
                let serial = String(1237 + index * 97)
                ("Page  \(serial)" as NSString).draw(at: CGPoint(x: 32, y: length - row - 25), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: NSColor.black
                ])
                if style == .mixed {
                    context.setFillColor(CGColor(red: 0.1, green: CGFloat(index % 11) / 12, blue: 0.8, alpha: 1))
                    context.fill(CGRect(x: 160, y: length - row - 24, width: 34 + index * 47 % 126, height: 21))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        let portrait = context.makeImage()!
        if !horizontal { return portrait }
        let landscape = Images.bitmap(length, cross)!
        landscape.translateBy(x: CGFloat(length), y: 0)
        landscape.rotate(by: .pi / 2)
        landscape.draw(portrait, in: CGRect(x: 0, y: 0, width: cross, height: length))
        return landscape.makeImage()!
    }

    private static func frame(_ image: CGImage, at offset: Int, horizontal: Bool, count: Int = extent) -> CGImage {
        let rect = horizontal ? CGRect(x: offset, y: 0, width: count, height: image.height)
                              : CGRect(x: 0, y: offset, width: image.width, height: count)
        return image.cropping(to: rect)!
    }

    private static func toolbar(_ image: CGImage, horizontal: Bool) -> CGImage {
        let context = Images.bitmap(image.width, image.height)!
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.draw(image, in: rect)
        context.setFillColor(CGColor(gray: 0.18, alpha: 1))
        context.fill(rect.divided(atDistance: 62, from: horizontal ? .minXEdge : .maxYEdge).slice)
        context.setFillColor(CGColor(gray: 0.89, alpha: 1))
        context.fill(rect.divided(atDistance: 38, from: horizontal ? .maxXEdge : .minYEdge).slice)
        return context.makeImage()!
    }

    private static func samePixels(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        func rgba(_ image: CGImage) -> Data {
            let context = Images.bitmap(image.width, image.height)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return withExtendedLifetime(context) { Data(bytes: context.data!, count: context.bytesPerRow * image.height) }
        }
        return rgba(a) == rgba(b)
    }

    private static func check(_ success: Bool, _ message: String) throws {
        if !success { throw SnapError(message) }
    }
}
