import AVFoundation
import VideoToolbox

// Calls are serialized on the SCStream sample queue. Keep at most one screen
// surface for a final frame so static content has the correct duration.
final class HEVCWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let url: URL
    private let interval: CMTime
    private var start: CMTime?
    private var lastFrame: CMSampleBuffer?
    private var audioTime = CMTime.invalid
    private var finishing = false
    private var failure: Error {
        writer.error ?? SnapError(L("无法写入 HEVC 视频。","Couldn’t write the HEVC video."))
    }

    init(url:URL,width:Int,height:Int,fps:Int,audio:Bool) throws {
        guard width >= 48, height >= 48, width.isMultiple(of:2), height.isMultiple(of:2),
              width <= 3840, height <= 3840, (1...60).contains(fps) else {
            throw SnapError(L("不支持此 HEVC 录制尺寸或帧率。","Unsupported HEVC dimensions or frame rate."))
        }
        self.url = url
        interval = CMTime(value:1,timescale:CMTimeScale(fps))
        writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        // Avoid an unbounded software encode when hardware resources are unavailable.
        let bits = min(48_000_000,max(1_000_000,Int(Double(width*height) * (2.8 + Double(fps) * 0.036))))
        let settings: [String:Any] = [
            AVVideoCodecKey:AVVideoCodecType.hevc,
            AVVideoWidthKey:width,AVVideoHeightKey:height,
            AVVideoEncoderSpecificationKey:[kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String:true],
            AVVideoCompressionPropertiesKey:[
                AVVideoExpectedSourceFrameRateKey:fps, AVVideoAverageBitRateKey:bits,
                AVVideoMaxKeyFrameIntervalKey:fps*2, AVVideoAllowFrameReorderingKey:false
            ] as [String:Any]
        ]
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else {
            throw SnapError(L("此设备无法录制 HEVC。","HEVC recording is unavailable on this device."))
        }
        video = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw SnapError(L("无法建立视频轨道。","Couldn’t create the video track.")) }
        writer.add(video)
        if audio {
            let track = AVAssetWriterInput(mediaType:.audio,outputSettings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:48000,
                AVNumberOfChannelsKey:2, AVEncoderBitRateKey:160000
            ])
            track.expectsMediaDataInRealTime = true
            guard writer.canAdd(track) else { throw SnapError(L("无法建立音轨。","Couldn’t create the audio track.")) }
            writer.add(track)
            self.audio = track
        } else { self.audio = nil }
        guard writer.startWriting() else { throw failure }
    }

    func appendVideo(_ sample:CMSampleBuffer) throws {
        guard !finishing, sample.isValid, CMSampleBufferDataIsReady(sample), sample.imageBuffer != nil else { return }
        guard writer.status == .writing else { throw failure }
        let time = sample.presentationTimeStamp
        guard time.isNumeric, video.isReadyForMoreMediaData else { return }
        if let lastFrame, time <= lastFrame.presentationTimeStamp { return }
        if start == nil {
            writer.startSession(atSourceTime:time)
            start = time
        }
        guard video.append(sample) else { throw failure }
        lastFrame = sample
    }
    func appendAudio(_ sample:CMSampleBuffer) throws {
        guard !finishing, let audio, let start, sample.isValid, CMSampleBufferDataIsReady(sample) else { return }
        guard writer.status == .writing else { throw failure }
        let time = sample.presentationTimeStamp
        guard time.isNumeric, time >= start, !audioTime.isNumeric || time > audioTime else { return }
        guard audio.isReadyForMoreMediaData else { return }
        guard audio.append(sample) else { throw failure }
        audioTime = time
    }
    func cancel() {
        guard !finishing else { return }
        finishing = true
        lastFrame = nil
        if writer.status == .writing { writer.cancelWriting() }
    }

    func finish(at end:CMTime,completion:@escaping (Result<URL,Error>)->Void) {
        guard !finishing, let last = lastFrame, writer.status == .writing else {
            let error = writer.error ?? SnapError(L("没有可用的 HEVC 画面。","No usable HEVC frames were recorded."))
            cancel()
            completion(.failure(error))
            return
        }
        finishing = true
        lastFrame = nil
        let pts = last.presentationTimeStamp
        let stop = end.isNumeric && end > pts ? end : pts + interval
        if stop - pts > interval, video.isReadyForMoreMediaData {
            var timing = CMSampleTimingInfo(duration:interval,presentationTimeStamp:stop-interval,decodeTimeStamp:.invalid)
            var duplicate: CMSampleBuffer?
            if CMSampleBufferCreateCopyWithNewTiming(allocator:kCFAllocatorDefault,sampleBuffer:last,
                   sampleTimingEntryCount:1,sampleTimingArray:&timing,sampleBufferOut:&duplicate) == noErr,
               let duplicate, !video.append(duplicate) {
                completion(.failure(failure)); return
            }
        }
        writer.endSession(atSourceTime:stop)
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [writer,url] in
            if writer.status == .completed { completion(.success(url)) }
            else { completion(.failure(writer.error ?? SnapError(L("保存 HEVC 录屏失败。","Couldn’t finish the HEVC recording.")))) }
        }
    }
}
