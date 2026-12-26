import AppKit
import AVFoundation
import ScreenCaptureKit

enum MovieScope: String, CaseIterable {
    case area, window, screen
}

struct MovieOptions {
    let fps: Int
    let edge: Int
    let cursor: Bool
    let clicks: Bool
    let systemAudio: Bool
    let microphone: Bool
    let gif: Bool
    let preferHEVC: Bool
    init(defaults d:UserDefaults = .standard) {
        let requestedFPS = d.integer(forKey:"fps"), requestedEdge = d.integer(forKey:"edge")
        fps = [24,30,60].contains(requestedFPS) ? requestedFPS : 30
        edge = [1280,1920,2560,3840].contains(requestedEdge) ? requestedEdge : 2560
        gif = d.bool(forKey:"gif")
        preferHEVC = d.string(forKey:"recordCodec") != "h264"
        cursor = d.bool(forKey:"movieCursor")
        clicks = d.bool(forKey:"clicks")
        systemAudio = !gif && d.bool(forKey:"systemAudio")
        microphone = !gif && d.bool(forKey:"microphone")
    }
    enum Pipeline: Equatable { case nativeHEVC, writerHEVC, nativeAVC }
    func pipeline(nativeHEVC:Bool) -> Pipeline {
        guard preferHEVC else { return .nativeAVC }
        if nativeHEVC { return .nativeHEVC }
        // The native sink mixes the microphone and system audio on one clock.
        // Preserve its mix when both are requested and convert on export.
        return systemAudio && microphone ? .nativeAVC : .writerHEVC
    }
    func dimensions(_ width: Int,_ height: Int) -> (Int,Int) {
        // 4:2:0 output is chroma-subsampled, so both dimensions should be even.
        let factor = min(1,Double(edge)/Double(max(1,width,height)), sqrt(8_294_400 / (Double(max(1,width))*Double(max(1,height)))))
        func even(_ value: Int) -> Int { max(2,Int(Double(value)*factor) / 2 * 2) }
        return (even(width),even(height))
    }

    func pixelFormat(native: OSType, singleWindow: Bool) -> OSType {
        // ScreenCaptureKit draws click rings only into BGRA. Keep alpha until
        // encoding for standalone windows, including their translucent edges.
        guard !clicks, !singleWindow else { return kCVPixelFormatType_32BGRA }
        switch native {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return native
        default: return kCVPixelFormatType_32BGRA
        }
    }

    func streamConfiguration(width: Int, height: Int, sourceRect: CGRect?) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = true
        if let sourceRect { config.sourceRect = sourceRect }
        // GIF is an export preference. The user may still save the original MP4.
        (config.width,config.height) = dimensions(width,height)
        config.minimumFrameInterval = CMTime(value:1,timescale:Int32(fps))
        // Preserve the system's native YCbCr range, color space and matrix.
        config.pixelFormat = pixelFormat(native:config.pixelFormat,singleWindow:sourceRect == nil)
        config.showsCursor = cursor; config.showMouseClicks = clicks
        config.capturesAudio = systemAudio; config.captureMicrophone = microphone
        config.excludesCurrentProcessAudio = true
        return config
    }
}

// Deliver video and (at most) one audio source on one serial queue. All media
// work stays off the UI thread. The stream owns the clock and the pixel buffers.
private final class ScreenFrameSink: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label:"org.example.Snaplet.hevc",qos:.userInitiated)
    private let writer: HEVCWriter
    private let didFail: (Error) -> Void
    private var ended = false
    private var anchor: (pts:CMTime,host:CMTime)?

    init(writer:HEVCWriter,failed:@escaping (Error)->Void) {
        self.writer = writer
        self.didFail = failed
    }
    func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard !ended, sample.isValid, sample.presentationTimeStamp.isNumeric else { return }
        do {
            switch type {
            case .screen:
                guard let metadata = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
                      let status = metadata.first?[.status] as? Int, SCFrameStatus(rawValue:status) == .complete,
                      sample.imageBuffer != nil else { return }
                if anchor == nil { anchor = (sample.presentationTimeStamp,CMClockGetTime(CMClockGetHostTimeClock())) }
                try writer.appendVideo(sample)
            case .audio,.microphone:
                try writer.appendAudio(sample)
            @unknown default: break
            }
        } catch {
            ended = true
            writer.cancel()
            didFail(error)
        }
    }
    func cancel() {
        queue.async { [self] in ended = true; writer.cancel() }
    }
    func finish(completion:@escaping (Result<URL,Error>)->Void) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { [self] in
            guard !ended else { return }
            ended = true
            let end = anchor.map { $0.pts + (now - $0.host) } ?? .invalid
            writer.finish(at:end,completion:completion)
        }
    }
}

@MainActor final class MovieRecorder: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    let options: MovieOptions
    private let file: URL
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var direct: ScreenFrameSink?
    private var finalizing = false
    private var stopPending = false
    private var ready = false
    private var deadline: Task<Void,Never>?
    private var completed = false
    private var finish: ((Result<URL,Error>) -> Void)?
    var onStart: (() -> Void)?
    var onIncomplete: ((String) -> Void)?
    private var recovering = false
    init(options:MovieOptions, finish:@escaping (Result<URL,Error>) -> Void) {
        self.options = options
        self.finish = finish
        file = FileManager.default.temporaryDirectory
            .appendingPathComponent("Snaplet-\(UUID().uuidString)",isDirectory:true)
            .appendingPathComponent("Recording.mp4")
    }
    func begin(screen:NSScreen,rect:CGRect?,window:SCWindow?,nativeHEVCAllowed:Bool = true) async {
        do {
            if options.microphone {
                guard await AVCaptureDevice.requestAccess(for:.audio) else {
                    throw SnapError(L("没有麦克风权限。请在系统设置中允许访问，或关闭录制麦克风。",
                                      "Allow microphone access in System Settings or turn off microphone recording."))
                }
            }
            guard !stopPending && !completed else { throw CancellationError() }
            armDeadline(seconds:25,message:L("启动录制超时。", "Timed out starting the recording."))
            let target = try await ScreenTarget.resolve(screen:screen,region:rect,window:window)
            guard !stopPending && !completed else { throw CancellationError() }
            guard min(target.width,target.height) >= 48 else {
                throw SnapError(L("录制区域太小，请重新选择。", "The recording area is too small. Select a larger area."))
            }
            let config = options.streamConfiguration(width:target.width,height:target.height,
                                                     sourceRect:window == nil ? target.rect : nil)
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
            let preferred = SCRecordingOutputConfiguration()
            preferred.outputFileType = .mp4
            let pipeline = options.pipeline(nativeHEVC:nativeHEVCAllowed && preferred.availableVideoCodecTypes.contains(.hevc))
            let stream: SCStream
            do {
                stream = try attachRecorder(filter:target.filter,config:config,pipeline:pipeline)
            } catch {
                // Fallback is allowed only before the stream starts. Never throw
                // away or silently restart an in-progress capture.
                guard pipeline != .nativeAVC || config.pixelFormat != kCVPixelFormatType_32BGRA else { throw error }
                config.pixelFormat = kCVPixelFormatType_32BGRA
                stream = try attachRecorder(filter:target.filter,config:config,pipeline:.nativeAVC)
            }
            self.stream = stream
            guard !stopPending else { throw CancellationError() }
            try await stream.startCapture()
            if completed { try? await stream.stopCapture(); return }
            ready = true
            if stopPending { stopStream() }
            else {
                deadline?.cancel(); deadline = nil
                if direct != nil { onStart?() }
            }
        } catch { tryRecover(error) }
    }
    private func attachRecorder(filter:SCContentFilter,config:SCStreamConfiguration,pipeline:MovieOptions.Pipeline) throws -> SCStream {
        if pipeline == .writerHEVC {
            config.queueDepth = 5
            let source = SCStream(filter:filter,configuration:config,delegate:self)
            // A separate working file prevents a failed encoder setup from
            // overwriting the system recorder's fallback destination.
            let url = file.deletingLastPathComponent().appendingPathComponent("HEVC.mp4")
            let writer = try HEVCWriter(url:url,width:config.width,height:config.height,fps:options.fps,
                                        audio:options.systemAudio || options.microphone)
            let receiver = ScreenFrameSink(writer:writer) { [weak self] error in
                Task { @MainActor in self?.resolve(.failure(error)) }
            }
            do {
                try source.addStreamOutput(receiver,type:.screen,sampleHandlerQueue:receiver.queue)
                if options.systemAudio || options.microphone {
                    try source.addStreamOutput(receiver,type:options.microphone ? .microphone : .audio,sampleHandlerQueue:receiver.queue)
                }
            } catch {
                writer.cancel()
                throw error
            }
            direct = receiver
            return source
        }
        let stream = SCStream(filter:filter,configuration:config,delegate:self)
        let sink = SCRecordingOutputConfiguration()
        sink.outputURL = file
        sink.outputFileType = .mp4; sink.videoCodecType = pipeline == .nativeHEVC ? .hevc : .h264
        let recording = SCRecordingOutput(configuration:sink,delegate:self)
        try stream.addRecordingOutput(recording)
        output = recording
        return stream
    }
    func stop() {
        if stopPending || completed { return }
        stopPending = true
        if stream == nil { resolve(.failure(CancellationError())); return }
        armDeadline(seconds:15,message:L("停止录制超时。", "Timed out stopping the recording."))
        if ready { stopStream() }
    }
    private func stopWithoutWaiting() { stream?.stopCapture(completionHandler:nil) }
    private func armDeadline(seconds:Int,message:@autoclosure @escaping () -> String) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard let self, !self.completed else { return }
            self.stopPending = true
            self.stopWithoutWaiting()
            self.tryRecover(SnapError(message()))
        }
    }
    private func stopStream() {
        guard let stream else { return }
        stream.stopCapture { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if self.direct != nil { self.finishDirect() }
                else if let error { self.tryRecover(error) }
            }
        }
    }
    private func finishDirect() {
        guard let direct, !completed, !finalizing else { return }
        finalizing = true
        armDeadline(seconds:20,message:L("保存 HEVC 超时。","HEVC finalization timed out."))
        direct.finish { [weak self] result in
            Task { @MainActor in self?.resolve(result) }
        }
    }
    private func tryRecover(_ error: Error) {
        guard !completed && !recovering else { return }
        if direct != nil {
            if ready && !finalizing { finishDirect() }
            else { resolve(.failure(error)) }
            return
        }
        guard ((try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) > 0 else {
            resolve(.failure(error)); return
        }
        recovering = true
        let original = file
        stream?.stopCapture(completionHandler:nil)
        // Keep any nonempty file available for explicit export even when the movie
        // index is damaged. The preview falls back to a lossless original copy.
        Task { [weak self] in
            let asset = AVURLAsset(url:original)
            let duration = try? await asset.load(.duration).seconds
            let hasVideo = (try? await asset.loadTracks(withMediaType:.video).isEmpty) == false
            guard let self, !self.completed else { return }
            if !hasVideo || !(duration.map { $0.isFinite && $0 > 0 } ?? false) {
                self.onIncomplete?(L("原片可能不完整，可尝试导出原始 MP4。", "The recording may be incomplete. Try exporting the original MP4."))
            }
            self.resolve(.success(original))
        }
        Task { [weak self] in
            try? await Task.sleep(for:.seconds(5))
            guard let self,!self.completed else { return }
            self.onIncomplete?(L("原片读取超时，可尝试导出原始 MP4。", "Timed out reading the recording. Try exporting the original MP4."))
            self.resolve(.success(original))
        }
    }
    private func resolve(_ result: Result<URL,Error>) {
        guard !completed else { return }
        completed = true; deadline?.cancel(); deadline = nil
        let callback = finish; finish = nil
        let lastStream = stream; stream = nil; output = nil
        let receiver = direct; direct = nil
        if case .failure = result {
            receiver?.cancel()
            lastStream?.stopCapture(completionHandler:nil)
            try? FileManager.default.removeItem(at:file.deletingLastPathComponent())
        }
        callback?(result)
    }
    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in if output === recordingOutput && !completed && !stopPending { onStart?() } }
    }
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard output === recordingOutput, !completed else { return }
            if !stopPending { self.stopWithoutWaiting() }
            if ((try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0) > 0 {
                resolve(.success(file))
            } else {
                resolve(.failure(SnapError(L("本次录制没有写入可用的视频帧。", "No usable video frames were recorded."))))
            }
        }
    }
    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in if output === recordingOutput { tryRecover(error) } }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            guard self.stream === stream else { return }
            if direct != nil { finishDirect(); return }
            // The OS stop control also stops the stream. Give the muxer time to finish.
            try? await Task.sleep(for:.seconds(2))
            tryRecover(error)
        }
    }
}
