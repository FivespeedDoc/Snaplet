import AVFoundation
import Darwin
import ImageIO
#if TESTS
import ScreenCaptureKit
#endif

@MainActor enum MovieExportTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    #if TESTS
    // The standalone codec checks omit the recorder. These configuration
    // checks exercise ScreenCaptureKit without enumerating or capturing screens.
    private static func checkStreamConfiguration() {
        let suite = "Snaplet-MovieTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let rect = CGRect(x: 17, y: 8, width: 1920, height: 1080)
        let bgra = kCVPixelFormatType_32BGRA
        let video = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let native = SCStreamConfiguration().pixelFormat
        for gif in [true, false] {
            for clicks in [true, false] {
                defaults.setPersistentDomain(["fps": 60, "edge": 3840, "gif": gif, "clicks": clicks,
                                              "movieCursor": false, "systemAudio": true, "microphone": true],
                                             forName: suite)
                let options = MovieOptions(defaults: defaults)
                for format in [video, full, bgra, OSType(0)] {
                    let expected = !clicks && [video, full].contains(format) ? format : bgra
                    precondition(options.pixelFormat(native: format, singleWindow: false) == expected)
                    precondition(options.pixelFormat(native: format, singleWindow: true) == bgra)
                }
                let config = options.streamConfiguration(width: 3840, height: 2160, sourceRect: rect)
                precondition(config.width == 3840 && config.height == 2160 && config.sourceRect == rect)
                precondition(config.minimumFrameInterval == CMTime(value: 1, timescale: 60))
                precondition(config.pixelFormat == options.pixelFormat(native: native, singleWindow: false))
                precondition(!config.showsCursor && config.showMouseClicks == clicks)
                precondition(config.captureMicrophone == !gif && config.capturesAudio == !gif)
                precondition(config.excludesCurrentProcessAudio)
                let window = options.streamConfiguration(width: 855, height: 525, sourceRect: nil)
                precondition(window.ignoreShadowsSingleWindow && window.pixelFormat == bgra)
                precondition(window.width == 854 && window.height == 524)
            }
        }
    }
    #endif

    private static func videoSubtype(_ url: URL) async throws -> String {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              let format = try await track.load(.formatDescriptions).first else {
            throw Failure("Missing video track or format in \(url.lastPathComponent)")
        }
        var code = CMFormatDescriptionGetMediaSubType(format).bigEndian
        return withUnsafeBytes(of: &code) { String(decoding: $0, as: UTF8.self) }
    }

    // Inspect the written tracks, independently of any requested export preset.
    @discardableResult static func checkRecording(at sample: URL, hevc: Bool = false) async throws -> String {
        func isHEVC(_ code: String) -> Bool { code == "hvc1" || code == "hev1" }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.mp4")
        let mp4 = directory.appendingPathComponent("trim.mp4")
        let gif = directory.appendingPathComponent("trim.gif")
        let original = directory.appendingPathComponent("original.mp4")
        let converted = directory.appendingPathComponent("converted.mp4")
        try FileManager.default.copyItem(at: sample, to: source)
        let duration = try await AVURLAsset(url: source).load(.duration).seconds
        guard duration >= 1.3, var trim = MovieTrim(duration: duration) else { throw Failure("Invalid sample clip") }
        let input = try await videoSubtype(source)
        guard hevc ? isHEVC(input) : input == "avc1" else { throw Failure("Unexpected source subtype \(input)") }
        try await MovieExporter.write(source, to: original, trim: trim, gif: false, locallyRecorded: true,
                                      preferHEVC: hevc, progress: { _ in })
        let whole = try await videoSubtype(original)
        guard input == whole, FileManager.default.contentsEqual(atPath: source.path, andPath: original.path) else {
            throw Failure("Full-length movie changed")
        }
        var details = ["\(input) → \(whole) " + L("原片", "original")]
        var failures = [String]()
        do {
            try await MovieExporter.write(source, to: converted, trim: trim, gif: false,
                                          locallyRecorded: true, preferHEVC: !hevc, progress: { _ in })
            let subtype = try await videoSubtype(converted)
            let length = try await AVURLAsset(url: converted).load(.duration).seconds
            guard (hevc ? subtype == "avc1" : isHEVC(subtype)), abs(length - duration) < 0.08 else {
                throw Failure("Unexpected conversion result \(subtype) (\(length) s)")
            }
            details.append(L("全片转码", "transcoded") + " \(subtype)")
        } catch { failures.append("Conversion from \(input): \(error.localizedDescription)") }
        trim.setStart(0.4)
        trim.setEnd(1.3)
        do {
            try await MovieExporter.write(source, to: mp4, trim: trim, gif: false, locallyRecorded: true, progress: { _ in })
            let actual = try await AVURLAsset(url: mp4).load(.duration).seconds
            guard abs(actual - 0.9) < 0.08 else { throw Failure("Unexpected playback duration \(actual)") }
            let subtype = try await videoSubtype(mp4)
            guard isHEVC(subtype) else { throw Failure("Unexpected trim subtype \(subtype)") }
            details.append(L("裁剪", "trimmed") + " \(subtype)")
        } catch { failures.append("MP4: \(error.localizedDescription)") }
        do {
            try await MovieExporter.write(source, to: gif, trim: trim, gif: true, progress: { _ in })
            guard let output = CGImageSourceCreateWithURL(gif as CFURL, nil), CGImageSourceGetCount(output) == 9,
                  CGImageSourceCreateImageAtIndex(output, 8, nil) != nil else { throw Failure("Expected 9 frames") }
            details.append(L("GIF 9 帧", "GIF 9 frames"))
        } catch { failures.append("GIF: \(error.localizedDescription)") }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let expected = [source, mp4, gif, original, converted].map(\.lastPathComponent)
        if !Set(files.map(\.lastPathComponent)).isSubset(of: expected) { failures.append("Unexpected temporary files") }
        let report = details.joined(separator: " · ")
        if !failures.isEmpty { throw Failure(([report] + failures).joined(separator: "\n")) }
        return report
    }

    static func run() async throws {
        #if TESTS
        checkStreamConfiguration()
        #endif
        precondition(MovieTrim(duration: 0) == nil && MovieTrim(duration: .nan) == nil)
        precondition(MovieTrim(duration: .infinity) == nil)
        precondition(MovieTrim.clock(3723.45) == "1:02:03.45")
        var brief = MovieTrim(duration: 0.04)!
        brief.setEnd(-1)
        brief.setStart(1)
        precondition(brief.isWhole)
        precondition(MovieGIFPlan(brief).summary == L("无声 · 最长边 960 px · 1 帧", "Silent · Up to 960 px · 1 frame"))
        var clip = MovieTrim(duration: 10.25)!
        clip.setStart(11)
        clip.setEnd(-1)
        precondition(abs(clip.length - 0.1) < 0.0001)
        clip.setStart(-5)
        clip.setEnd(100)
        precondition(clip.isWhole)
        clip.setStart(2)
        clip.setEnd(2.35)
        precondition(clip.timeRange.start.seconds == 2 && abs(clip.timeRange.duration.seconds - 0.35) < 0.0001)
        let plan = MovieGIFPlan(clip)
        let total = (0..<plan.count).map(plan.delay).reduce(0,+)
        precondition(abs(total - clip.length) <= 0.005)
        let long = MovieGIFPlan(MovieTrim(duration: 210)!)
        precondition(long.count == 600 && long.edge == 640 && long.step == 0.35)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("test.gif")
        try await MovieExporter.encodeGIF(to: output, trim: clip, progress: { _ in }) { time in
            precondition(time.seconds >= 2 && time.seconds < 2.35)
            let context = CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: (time.seconds - 2) * 2, green: 0.3, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 48, height: 32))
            return context.makeImage()!
        }
        let gif = CGImageSourceCreateWithURL(output as CFURL, nil)!
        precondition(CGImageSourceGetCount(gif) == plan.count)
        var delay = 0.0
        for index in 0..<plan.count {
            let properties = CGImageSourceCopyPropertiesAtIndex(gif, index, nil) as! [CFString: Any]
            let timing = properties[kCGImagePropertyGIFDictionary] as! [CFString: Any]
            delay += timing[kCGImagePropertyGIFDelayTime] as! Double
        }
        precondition(abs(delay - clip.length) <= 0.005)

        // Coalescing progress callbacks must not skip any encoded frames.
        let many = MovieTrim(duration: 12)!
        let longer = directory.appendingPathComponent("many.gif")
        var updates: [Double] = []
        let sample = CGImageSourceCreateImageAtIndex(gif, 0, nil)!
        try await MovieExporter.encodeGIF(to: longer, trim: many, progress: { updates.append($0) }) { _ in sample }
        let encoded = CGImageSourceCreateWithURL(longer as CFURL, nil)!
        precondition(CGImageSourceGetCount(encoded) == MovieGIFPlan(many).count)
        precondition(updates.last == 0.96 && updates.count <= 96)
        precondition(zip(updates, updates.dropFirst()).allSatisfy(<))

        // A whole recording must be copied byte-for-byte, even when preview is unavailable.
        let original = directory.appendingPathComponent("source.mp4")
        let saved = directory.appendingPathComponent("saved.mp4")
        let contents = Data([0, 1, 2, 3, 4])
        let previous = Data([5, 6])
        try contents.write(to: original)
        try previous.write(to: saved)
        let fresh = directory.appendingPathComponent("new.mp4")
        try await MovieExporter.write(original, to: fresh, trim: nil, gif: false, locallyRecorded: true, progress: { _ in })
        precondition(FileManager.default.contentsEqual(atPath: original.path, andPath: fresh.path))
        try previous.write(to: fresh)
        let unchanged = try Data(contentsOf: original)
        precondition(unchanged == contents)

        // A private attribute must never follow the exported video.
        let attribute = "com.snaplet.test-private"
        if setxattr(original.path, attribute, "x", 1, 0, 0) == 0 {
            let clean = directory.appendingPathComponent("clean.mp4")
            try await MovieExporter.write(original, to: clean, trim: nil, gif: false, locallyRecorded: true, progress: { _ in })
            precondition(getxattr(clean.path, attribute, nil, 0, 0, 0) == -1)
            precondition(FileManager.default.contentsEqual(atPath: original.path, andPath: clean.path))
        }
        let task = Task { try await MovieExporter.write(original, to: saved, trim: nil, gif: false, progress: { _ in }) }
        task.cancel()
        do {
            try await task.value
            preconditionFailure("The cancelled export unexpectedly succeeded")
        } catch is CancellationError {}
        let untouched = try Data(contentsOf: saved)
        precondition(untouched == previous)
        try await MovieExporter.write(original, to: saved, trim: brief, gif: false, locallyRecorded: true, progress: { _ in })
        let copy = try Data(contentsOf: saved)
        let source = try Data(contentsOf: original)
        precondition(copy == contents && source == contents)
    }
}
