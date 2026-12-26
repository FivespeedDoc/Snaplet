import AVFoundation
import CoreML
import Vision
import VideoToolbox
import os

// The synthetic codec session is independent of ScreenCaptureKit. Do not
// report its encoder as the one selected inside SCRecordingOutput.
enum AccelerationChecks {
    static func deviceName(_ device: MLComputeDevice) -> String {
        switch device {
        case .neuralEngine: "ANE"
        case .cpu: "CPU"
        case .gpu: "GPU"
        @unknown default: "Other"
        }
    }
    static func ocr(_ image:CGImage) throws -> String {
        func makeRequest() -> VNRecognizeTextRequest {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans","zh-Hant","en-US"]
            request.automaticallyDetectsLanguage = true
            return request
        }
        let example = makeRequest()
        let options = try example.supportedComputeStageDevices
        let devices = options.map { stage,devices in
            "\(stage.rawValue): " + devices.map(deviceName).joined(separator:"/")
        }.sorted().joined(separator:", ")
        let report = "Vision  " + (devices.isEmpty ? "System" : devices)
        guard Recognition.preferNeuralEngine(example) else { return report }
        guard case .neuralEngine = example.computeDevice(for:.main) else { throw SnapError("Missing ANE assignment") }
        var assigned = [Double](), automatic = [Double]()
        for i in 0..<8 {
            for useANE in (i.isMultiple(of:2) ? [true,false] : [false,true]) {
                let request = makeRequest()
                if useANE && !Recognition.preferNeuralEngine(request) { throw SnapError("ANE unavailable") }
                let t = ProcessInfo.processInfo.systemUptime
                try VNImageRequestHandler(cgImage:image).perform([request])
                let ms = (ProcessInfo.processInfo.systemUptime - t) * 1000
                let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined() ?? ""
                guard text.lowercased().contains("capture"), text.replacingOccurrences(of:" ",with:"").contains("文字识别") else { throw SnapError("Device OCR mismatch: "+text) }
                if i > 0 {
                    if useANE { assigned.append(ms) } else { automatic.append(ms) }
                }
            }
        }
        return report + String(format:"\nVision OCR · System %.1f ms · ANE %.1f ms",automatic.sorted()[3],assigned.sorted()[3])
    }

    enum Codec: String, CaseIterable {
        case hevc = "HEVC (H.265)", h264 = "H.264"
        var type: CMVideoCodecType { self == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264 }
    }

    private static func check(_ status:OSStatus) throws {
        if status != noErr { throw SnapError("VideoToolbox error \(status)") }
    }

    private static func format(_ w:Int,_ h:Int) -> [String:Any] {
        [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
         kCVPixelBufferWidthKey as String:w,kCVPixelBufferHeightKey as String:h,
         kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]]
    }

    private static func testFrame(_ buffer:CVPixelBuffer, index:Int) throws {
        try check(CVPixelBufferLockBaseAddress(buffer,[]))
        defer { CVPixelBufferUnlockBaseAddress(buffer,[]) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { throw SnapError("Expected bi-planar video") }
        for plane in 0..<2 {
            guard let ptr = CVPixelBufferGetBaseAddressOfPlane(buffer,plane) else { throw SnapError("Missing video plane") }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer,plane)
            let height = CVPixelBufferGetHeightOfPlane(buffer,plane)
            memset(ptr,plane == 0 ? Int32(index * 4 + 20) : 128,stride * height)
            if plane == 0 {
                let row = index * (height - 16) / 48
                memset(ptr + row * stride, 230, 16 * stride)
            }
        }
    }

    static func codec(_ codec:Codec) throws -> String {
        let w = 1920, h = 1080
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder:true] as CFDictionary
        let attributes = format(w,h) as CFDictionary
        var result:VTCompressionSession?
        try check(VTCompressionSessionCreate(allocator:nil,width:Int32(w),height:Int32(h),codecType:codec.type,
                encoderSpecification:spec,imageBufferAttributes:attributes,compressedDataAllocator:nil,
                outputCallback:nil,refcon:nil,compressionSessionOut:&result))
        guard let encoder = result else { throw SnapError("No \(codec.rawValue) session") }
        defer { VTCompressionSessionInvalidate(encoder) }
        try check(VTSessionSetProperty(encoder,key:kVTCompressionPropertyKey_RealTime,value:kCFBooleanTrue))
        try check(VTCompressionSessionPrepareToEncodeFrames(encoder))
        let frames = OSAllocatedUnfairLock(initialState:0)
        for i in 0..<30 {
            var value:CVPixelBuffer?
            try check(CVPixelBufferCreate(kCFAllocatorDefault,w,h,kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,attributes,&value))
            guard let buffer = value else { throw SnapError("Missing pixel buffer") }
            try testFrame(buffer,index:i)
            try check(VTCompressionSessionEncodeFrame(encoder,imageBuffer:buffer,presentationTimeStamp:CMTime(value:Int64(i),timescale:30),
                        duration:CMTime(value:1,timescale:30),frameProperties:nil,infoFlagsOut:nil) { status,_,sample in
                guard status == noErr, let sample, CMSampleBufferDataIsReady(sample),
                      let description = CMSampleBufferGetFormatDescription(sample),
                      CMFormatDescriptionGetMediaSubType(description) == codec.type else { return }
                frames.withLock { $0 += 1 }
            })
        }
        try check(VTCompressionSessionCompleteFrames(encoder,untilPresentationTimeStamp:.invalid))
        var hardware:CFTypeRef?
        try check(withUnsafeMutablePointer(to:&hardware) { value in
            VTSessionCopyProperty(encoder,key:kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,allocator:nil,valueOut:value)
        })
        let encoded = frames.withLock { $0 }
        guard (hardware as? Bool) == true, encoded == 30 else { throw SnapError("No hardware encoder or dropped test frames (\(encoded)/30)") }
        return "VideoToolbox · \(codec.rawValue) 1080p · Hardware = true · \(encoded)/30"
    }

    // Keep fixture generation independent of the hardware-only probe so a
    // failed probe doesn't prevent checking the actual MP4 and GIF exporters.
    static func makeHEVCSample(at url:URL) async throws {
        let w = 640, h = 360
        let writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        let settings: [String:Any] = [AVVideoCodecKey:AVVideoCodecType.hevc, AVVideoWidthKey:w, AVVideoHeightKey:h]
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else { throw SnapError("HEVC MP4 unavailable") }
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:format(w,h))
        guard writer.canAdd(input) else { throw SnapError("Cannot add HEVC video track") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? SnapError("Cannot start HEVC writer") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime:.zero)
        guard let pool = adaptor.pixelBufferPool else { throw SnapError("HEVC buffer pool unavailable") }
        let deadline = ContinuousClock.now.advanced(by:.seconds(12))
        for index in 0..<48 {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? SnapError("HEVC writer stalled")
                }
                try await Task.sleep(for:.milliseconds(5))
            }
            var value:CVPixelBuffer?
            try check(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault,pool,&value))
            guard let buffer = value else { throw SnapError("Missing HEVC frame") }
            try testFrame(buffer,index:index)
            guard adaptor.append(buffer,withPresentationTime:CMTime(value:Int64(index),timescale:24)) else {
                throw writer.error ?? SnapError("Cannot write HEVC frame \(index)")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? SnapError("HEVC writer failed") }
    }
}
