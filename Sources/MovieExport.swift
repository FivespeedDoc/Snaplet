import AVFoundation
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct MovieTrim: Equatable {
    let duration: Double
    private(set) var start: Double = 0
    private(set) var end: Double
    var length: Double { end - start }
    var isWhole: Bool { start == 0 && end == duration }
    private var minimum: Double { min(duration, 0.1) }

    init?(duration: Double) {
        guard duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        end = duration
    }

    mutating func setStart(_ value: Double) {
        guard value.isFinite else { return }
        start = max(0, min(end - minimum, value))
    }

    mutating func setEnd(_ value: Double) {
        guard value.isFinite else { return }
        end = min(duration, max(start + minimum, value))
    }

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
    var timeRange: CMTimeRange { CMTimeRange(start: Self.time(start), end: Self.time(end)) }

    static func clock(_ seconds: Double) -> String {
        let ticks = Int((seconds * 100).rounded())
        let minutes = ticks / 6000
        let prefix = minutes >= 60 ? String(format: "%d:", minutes / 60) : ""
        return prefix + String(format: "%02d:%02d.%02d", minutes % 60, ticks / 100 % 60, ticks % 100)
    }
}

struct MovieGIFPlan {
    let count: Int
    let edge: Int
    let step: Double

    init(_ trim: MovieTrim) {
        // Bound the amount of image data for long recordings without cutting off the end.
        count = max(1, Int(min(600, (trim.length * 10).rounded())))
        edge = trim.length <= 15 ? 960 : trim.length <= 40 ? 800 : 640
        step = trim.length / Double(count)
    }

    var summary: String {
        let frames = count == 1 ? "1 frame" : "\(count) frames"
        return L("无声 · 最长边 \(edge) px · \(count) 帧", "Silent · Up to \(edge) px · \(frames)")
    }

    func delay(_ index: Int) -> Double {
        // GIF stores delays in centiseconds. Round cumulative times to avoid drift.
        let a = (Double(index) * step * 100).rounded()
        let b = (Double(index + 1) * step * 100).rounded()
        return max(2, b - a) / 100
    }
}

enum MovieExporter {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    typealias Progress = @MainActor @Sendable (Double) -> Void

    static func isHEVC(_ asset: AVAsset) async -> Bool? {
        guard let track = try? await asset.loadTracks(withMediaType:.video).first,
              let desc = try? await track.load(.formatDescriptions).first else { return nil }
        switch CMFormatDescriptionGetMediaSubType(desc) {
        case kCMVideoCodecType_HEVC, 0x68657631: return true // hvc1 / hev1
        case kCMVideoCodecType_H264: return false
        default: return nil
        }
    }

    static func write(_ source: URL, to destination: URL, trim: MovieTrim?, gif: Bool, locallyRecorded: Bool = false,
                      preferHEVC: Bool = true, progress: @escaping Progress) async throws {
        guard source.isFileURL, destination.isFileURL,
              source.standardizedFileURL != destination.standardizedFileURL else {
            throw Failure(L("请选择其他保存位置。", "Choose a different save location."))
        }
        try Task.checkCancellation()
        // Stage beside the private recording. Cancellation and encoder failures leave
        // an existing destination untouched. Only the final atomic write needs its URL.
        let work = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staged = work.appendingPathComponent(gif ? "clip.gif" : "clip.mp4")
        var result = source
        // ImageIO may leave sidecar files if the user cancels between frames.
        defer { if result == staged { try? FileManager.default.removeItem(at: work) } }
        let asset = AVURLAsset(url:source)
        let sourceHEVC = !gif && trim?.isWhole == true ? await isHEVC(asset) : nil
        try Task.checkCancellation()
        // Missing metadata leaves a damaged recording eligible for original recovery.
        let convert = sourceHEVC.map { $0 != preferHEVC } ?? false
        if gif || trim?.isWhole == false || convert {
            guard let trim else {
                throw Failure(L("无法读取视频时长，请保存原始 MP4。", "Couldn’t read the video duration. Save the original MP4."))
            }
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            result = staged
            if gif { try await makeGIF(asset, to: staged, trim: trim, progress: progress) }
            else { try await makeMP4(asset, to: staged, trim: trim, preferHEVC:preferHEVC, progress: progress) }
        }

        try Task.checkCancellation()
        let metadata = try result.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard metadata.isRegularFile == true, (metadata.fileSize ?? 0) > 0 else {
            throw Failure(L("录屏文件为空。", "The recording file is empty."))
        }
        await progress(0.99)
        try Task.checkCancellation()
        if (locallyRecorded || result == staged) && cloneNewFile(result, to: destination) { return }
        let data = try Data(contentsOf: result, options: .alwaysMapped)
        guard !data.isEmpty else { throw Failure(L("录屏文件为空。", "The recording file is empty.")) }
        try Task.checkCancellation()
        try data.write(to: destination, options: .atomic)
    }

    // clonefile publishes a complete file atomically and never replaces an
    // existing destination. Other volumes, sandbox denials and replacements
    // fall back to the regular atomic write. Never clone private metadata.
    private static func cloneNewFile(_ source: URL, to destination: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: source) else { return false }
        defer { try? file.close() }
        let fd = file.fileDescriptor
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > 0, info.st_uid == geteuid(), info.st_flags == 0,
              info.st_mode == mode_t(S_IFREG) | 0o600 || info.st_mode == mode_t(S_IFREG) | 0o644 else { return false }
        // macOS may attach its own provenance marker even to a new local file.
        let systemMarker = Array("com.apple.provenance".utf8CString)
        var names = [CChar](repeating: 0, count: systemMarker.count)
        let count = flistxattr(fd, &names, systemMarker.count, 0)
        guard count == 0 || (count == systemMarker.count && names == systemMarker) else { return false }
        return destination.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return fclonefileat(fd, AT_FDCWD, path, UInt32(CLONE_NOOWNERCOPY)) == 0
        }
    }

    private static func makeMP4(_ asset: AVAsset, to url: URL, trim: MovieTrim, preferHEVC: Bool, progress: @escaping Progress) async throws {
        let preset = preferHEVC ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: preset),
              session.supportedFileTypes.contains(.mp4) else {
            throw Failure(L("此编码暂不可用，请换一种编码或保存原片。","This codec is unavailable. Choose another codec or save the original."))
        }
        session.timeRange = trim.timeRange
        let monitor = Task {
            for await state in session.states(updateInterval: 0.2) {
                if Task.isCancelled { break }
                if case .exporting(let value) = state { await progress(value.fractionCompleted * 0.97) }
            }
        }
        defer { monitor.cancel() }
        try await session.export(to: url, as: .mp4)
        try Task.checkCancellation()
        guard await isHEVC(AVURLAsset(url:url)) == preferHEVC else {
            throw Failure(L("导出的视频编码与所选格式不符。请切换编码或保存原片。","The exported codec did not match. Select another codec or save the original."))
        }
    }

    private static func makeGIF(_ asset: AVAsset, to url: URL, trim: MovieTrim, progress: @escaping Progress) async throws {
        let plan = MovieGIFPlan(trim)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: plan.edge, height: plan.edge)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        try await encodeGIF(to: url, trim: trim, progress: progress) { time in
            try await generator.image(at: time).image
        }
    }

    static func encodeGIF(to url: URL, trim: MovieTrim, progress: @escaping Progress,
                          frameAt: (CMTime) async throws -> CGImage) async throws {
        let plan = MovieGIFPlan(trim)
        guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, plan.count, nil)
        else { throw Failure(L("无法创建 GIF 文件。", "Couldn’t create the GIF file.")) }
        CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var lastPercent = 0
        for index in 0..<plan.count {
            try Task.checkCancellation()
            let time = MovieTrim.time(trim.start + Double(index) * plan.step)
            let frame = try await frameAt(time)
            try Task.checkCancellation()
            autoreleasepool {
                let delay = plan.delay(index)
                let properties = [kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]
                CGImageDestinationAddImage(writer, frame, [kCGImagePropertyGIFDictionary: properties] as CFDictionary)
            }
            // The export UI shows whole percentages. Keep cancellation checks
            // per frame, but avoid a main-actor round trip for unchanged values.
            let percent = (index + 1) * 96 / plan.count
            if percent > lastPercent {
                lastPercent = percent
                await progress(Double(percent) / 100)
            }
        }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(writer) else {
            throw Failure(L("GIF 编码失败，请缩短片段后重试。", "Couldn’t encode the GIF. Select a shorter clip and try again."))
        }
    }
}
