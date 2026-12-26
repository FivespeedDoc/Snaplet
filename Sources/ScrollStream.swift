import CoreGraphics
import CoreMedia
import CoreVideo
import ScreenCaptureKit

// ScreenCaptureKit owns a small pool of IOSurfaces. Let it reuse them as soon
// as the callback exits, even if AppKit is still displaying an earlier frame.
private final class ScrollFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let width: Int
    private let height: Int
    private let space = CGColorSpace(name:CGColorSpace.sRGB)!
    private let continuation: AsyncThrowingStream<CGImage,Error>.Continuation

    init(width:Int, height:Int, continuation:AsyncThrowingStream<CGImage,Error>.Continuation) {
        self.width = width
        self.height = height
        self.continuation = continuation
    }

    func stream(_ stream:SCStream, didStopWithError error:Error) {
        continuation.finish(throwing:error)
    }

    func stream(_ stream:SCStream, didOutputSampleBuffer sample:CMSampleBuffer, of type:SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false)
                as? [[SCStreamFrameInfo:Any]],
              let raw = metadata.first?[.status] as? Int, SCFrameStatus(rawValue:raw) == .complete,
              let buffer = sample.imageBuffer else { return }
        autoreleasepool {
            guard let image = copyImage(buffer) else {
                continuation.finish(throwing:SnapError(L("无法读取滚动画面。","Couldn’t read the scrolling frame.")))
                return
            }
            continuation.yield(image)
        }
    }

    private func copyImage(_ buffer:CVPixelBuffer) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              (width...width+1).contains(CVPixelBufferGetWidth(buffer)),
              (height...height+1).contains(CVPixelBufferGetHeight(buffer)),
              CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        guard stride >= width * 4, let bytes = CVPixelBufferGetBaseAddress(buffer),
              let data = CFDataCreate(nil,bytes.assumingMemoryBound(to:UInt8.self),stride * height),
              let provider = CGDataProvider(data:data) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue))
        return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:stride,
                       space:space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
    }
}

@MainActor final class ScrollStream {
    private let capture: SCStream
    private let output: ScrollFrameOutput
    private let frames: AsyncThrowingStream<CGImage,Error>
    private let continuation: AsyncThrowingStream<CGImage,Error>.Continuation
    private var firstFrameTimeout: Task<Void,Never>?
    private var running = false
    private var closed = false
    private(set) var receivedFrame = false

    static func rate(width:Int,height:Int) -> Int32 {
        width * height <= 4_200_000 ? 60 : 30
    }
    static func capacity(width:Int,height:Int) -> Int {
        // Bound waiting frames to ~48 MiB, with at least one pending slot.
        min(5,max(1,12_582_912 / max(1,width * height)))
    }

    init(filter:SCContentFilter, configuration base:SCStreamConfiguration) throws {
        let width = base.width, height = base.height
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        if !base.sourceRect.isEmpty { config.sourceRect = base.sourceRect }
        config.ignoreShadowsSingleWindow = base.ignoreShadowsSingleWindow
        config.ignoreGlobalClipSingleWindow = base.ignoreGlobalClipSingleWindow
        config.includeChildWindows = base.includeChildWindows
        config.showsCursor = false
        config.capturesAudio = false
        config.captureMicrophone = false
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let fps = Self.rate(width:width,height:height)
        config.minimumFrameInterval = CMTime(value:1,timescale:fps)
        config.queueDepth = fps == 60 ? 5 : 3
        let capacity = Self.capacity(width:width,height:height)
        let channel = AsyncThrowingStream<CGImage,Error>.makeStream(bufferingPolicy:.bufferingNewest(capacity))
        frames = channel.stream
        continuation = channel.continuation
        output = ScrollFrameOutput(width:width,height:height,continuation:channel.continuation)
        let stream = SCStream(filter:filter,configuration:config,delegate:output)
        capture = stream
        let queue = DispatchQueue(label:"org.example.Snaplet.scroll.frames",qos:.userInitiated,autoreleaseFrequency:.workItem)
        try stream.addStreamOutput(output,type:.screen,sampleHandlerQueue:queue)
        // Time out only while acquiring the first image. An idle page may not
        // produce any new pixels for minutes.
        firstFrameTimeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(2)) } catch { return }
            self?.continuation.finish(throwing:SnapError(L("滚动画面启动超时。","Scrolling capture timed out.")))
        }
        Task {
            do {
                guard !closed else { return }
                try await capture.startCapture()
                if closed { try? await capture.stopCapture() }
                else { running = true }
            } catch { continuation.finish(throwing:error) }
        }
    }

    func next() async throws -> CGImage? {
        // finish() freezes the queue. Its buffered frames remain readable
        // until next() returns nil, even when the stream has already stopped.
        var iterator = frames.makeAsyncIterator()
        guard let image = try await iterator.next() else { return nil }
        receivedFrame = true
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        return image
    }

    func close() {
        guard !closed else { return }
        closed = true
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        continuation.finish()
        if running { capture.stopCapture(completionHandler:nil) }
    }
}

