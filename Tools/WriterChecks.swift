import AVFoundation

/// Offscreen integration checks for the actual recorder. No devices or screen access.
enum WriterChecks {
    private static let width = 640, height = 360, fps = 30
    private static let rate = 48_000
    private static let start = CMTime(value: 10, timescale: 1)
    private static let end = CMTime(value: 12, timescale: 1)

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func run() async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let files = FileManager.default
            let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: directory) }

            for (name, format) in [("420v", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                                   ("BGRA", kCVPixelFormatType_32BGRA)] {
                for moving in [false, true] {
                    let audio = moving == (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
                    let label = "\(name)-\(moving ? "motion" : "still")-\(audio ? "audio" : "silent")"
                    let file = directory.appendingPathComponent(label + ".mp4")
                    do {
                        let output = try await write(file, format: format, moving: moving, audio: audio)
                        try await verify(output, moving: moving, audio: audio)
                    } catch { throw Failure("\(label) · \(error.localizedDescription)") }
                }
            }
            return "HEVC · hvc1 · 640×360 · 2 s · 420v / BGRA · 4/4"
        }.value
    }

    private static func write(_ file: URL, format: OSType, moving: Bool, audio: Bool) async throws -> URL {
        let sink = try HEVCWriter(url: file, width: width, height: height, fps: fps, audio: audio)
        // Keep samples serialized and paced. A still screen contributes just one
        // frame, so the writer must hold it through the absolute stop timestamp.
        for index in 0..<(fps * 2) {
            let pts = start + CMTime(value: Int64(index), timescale: Int32(fps))
            if moving || index == 0 {
                try sink.appendVideo(video(format, index: index, at: pts))
            }
            if audio { try sink.appendAudio(silence(at: pts)) }
            try await Task.sleep(for: .nanoseconds(1_000_000_000 / fps))
        }
        return try await withCheckedThrowingContinuation { continuation in
            sink.finish(at: end) { [sink] result in
                withExtendedLifetime(sink) { continuation.resume(with: result) }
            }
        }
    }

    private static func video(_ format: OSType, index: Int, at time: CMTime) throws -> CMSampleBuffer {
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, format, attributes, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw Failure("Pixel buffer \(status)") }
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure("Pixel buffer lock") }
        do {
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let level = 40 + index * 3
            if format == kCVPixelFormatType_32BGRA {
                guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw Failure("Missing BGRA pixels") }
                var pixel = UInt32(0xff00_0000) | UInt32(level) * 0x010101
                memset_pattern4(address, &pixel, CVPixelBufferGetBytesPerRow(buffer) * height)
            } else {
                for plane in 0..<2 {
                    guard let address = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { throw Failure("Missing YUV plane") }
                    let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
                    memset(address, plane == 0 ? Int32(level) : 128, bytes)
                }
            }
        }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(fps)),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: buffer, formatDescription: CMVideoFormatDescription(imageBuffer: buffer),
                                  sampleTiming: timing)
    }

    private static func silence(at time: CMTime) throws -> CMSampleBuffer {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                         channels: 2, interleaved: true) else { throw Failure("PCM audio format") }
        let count = rate / fps, bytes = Int(format.streamDescription.pointee.mBytesPerFrame)
        let data = try CMBlockBuffer(length: count * bytes)
        try data.fillDataBytes(with: 0)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        return try CMSampleBuffer(dataBuffer: data, formatDescription: format.formatDescription, numSamples: count,
                                  sampleTimings: [timing], sampleSizes: [bytes])
    }

    private static func verify(_ file: URL, moving: Bool, audio: Bool) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        guard abs(duration - 2) < 0.08 else { throw Failure("Movie duration \(duration) s") }
        let videos = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        guard videos.count == 1, let video = videos.first, let description = try await video.load(.formatDescriptions).first,
              CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_HEVC else { throw Failure("Expected hvc1") }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard size.width == width, size.height == height else { throw Failure("Video size \(size.width)×\(size.height)") }
        guard sounds.count == (audio ? 1 : 0) else { throw Failure("Unexpected audio tracks \(sounds.count)") }
        // An audio track can hide a truncated video in the container duration.
        for track in videos + sounds {
            let range = try await track.load(.timeRange)
            guard abs(range.start.seconds) < 0.08, abs(range.duration.seconds - 2) < 0.08 else {
                throw Failure("\(track.mediaType.rawValue) interval \(range.start.seconds)…\(range.end.seconds) s")
            }
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        guard reader.canAdd(output) else { throw Failure("Cannot read video samples") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure("Cannot start sample reader") }
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += sample.numSamples }
        guard reader.status == .completed, count >= (moving ? fps : 1) else {
            throw reader.error ?? Failure("Only \(count) video samples")
        }
    }
}
