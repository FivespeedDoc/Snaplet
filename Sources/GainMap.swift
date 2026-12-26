import Accelerate
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO

enum GainMap {
    enum Failure: LocalizedError {
        case noHighlights, encoding, missingGainMap

        var errorDescription: String? {
            switch self {
            case .noHighlights:
                return L("所选区域没有超过 SDR 白点的高光。", "The selection has no highlights above SDR white.")
            case .encoding:
                return L("无法生成 HDR 截图。", "Couldn’t create the HDR screenshot.")
            case .missingGainMap:
                return L("无法验证 HEIC 中的 HDR 增益图。", "Couldn’t verify the HDR gain map in the HEIC file.")
            }
        }
    }

    private static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
    private static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private static let context = CIContext(options: [.workingColorSpace: linearP3, .cacheIntermediates: false])

    // A crop can inherit the full screen's headroom even when it contains only
    // SDR pixels. Conversely, half-float captures may have no headroom metadata.
    private static func headroom(_ image: CGImage) throws -> Float {
        guard let space = image.colorSpace,
              CGColorSpaceUsesExtendedRange(space) || CGColorSpaceUsesITUR_2100TF(space) else { return 1 }
        let peak = try measuredPeak(image)
        // Ignore rounding noise from color conversion near reference white.
        guard peak.isFinite else { throw Failure.encoding }
        return peak > 1.01 ? peak : 1
    }

    private static func measuredPeak(_ image: CGImage) throws -> Float {
        // Crops of a single ScreenCaptureKit image can report the same
        // calculatedContentHeadroom even when only one contains HDR pixels.
        // Reduce the visible extent in linear light and read just one pixel.
        let input = CIImage(cgImage: image)
        let filter = CIFilter.areaMaximum()
        filter.inputImage = input
        filter.extent = input.extent
        guard let output = filter.outputImage else { throw Failure.encoding }
        var pixel = SIMD4<Float>(repeating:.nan)
        context.render(output, toBitmap: &pixel, rowBytes: MemoryLayout<SIMD4<Float>>.stride,
                       bounds: output.extent, format: .RGBAf, colorSpace: linearP3)
        guard pixel.x.isFinite, pixel.y.isFinite, pixel.z.isFinite else {
            return try softwarePeak(image)
        }
        return max(pixel.x, pixel.y, pixel.z)
    }

    // CIContext.render can leave the destination untouched if no rendering
    // service is available. Decode the selected pixels in bounded strips.
    static func softwarePeak(_ image: CGImage) throws -> Float {
        let width = image.width
        let rows = max(1, min(image.height, 524_288 / width))
        let info: CGBitmapInfo = [.floatComponents, .byteOrder32Little,
                                 CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
        guard let buffer = CGContext(data:nil, width:width, height:rows, bitsPerComponent:32,
                                     bytesPerRow:width * 16, space:linearP3, bitmapInfo:info.rawValue),
              let pixels = buffer.data?.assumingMemoryBound(to:Float.self) else { throw Failure.encoding }
        buffer.setBlendMode(.copy)
        buffer.interpolationQuality = .none
        _ = buffer.setEDRTargetHeadroom(0)
        var peak:Float = 1
        for start in stride(from:0, to:image.height, by:rows) {
            let height = min(rows, image.height - start)
            guard let part = image.cropping(to:CGRect(x:0,y:start,width:width,height:height)) else {
                throw Failure.encoding
            }
            buffer.draw(part, in:CGRect(x:0,y:rows-height,width:width,height:height))
            // Alpha is bounded by one. It cannot create an HDR highlight.
            var result:Float = 0
            vDSP_maxv(pixels, 1, &result, vDSP_Length(4 * width * height))
            peak = max(peak, result)
        }
        return peak
    }

    static func encode(_ image: CGImage) throws -> Data {
        let peak = try headroom(image)
        guard peak > 1 else { throw Failure.noHighlights }
        let hdr = CIImage(cgImage: image, options: [.contentHeadroom: peak])
        let toneMap = CIFilter.toneMapHeadroom()
        toneMap.inputImage = hdr
        toneMap.sourceHeadroom = peak
        toneMap.targetHeadroom = 1
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        // Core Image computes the ISO gain map from the two aligned renditions.
        guard let base = toneMap.outputImage,
              let data = context.heifRepresentation(of: base, format: .RGBA8, colorSpace: displayP3,
                                                    options: [.hdrImage: hdr, quality: 0.98]) else {
            throw Failure.encoding
        }
        guard hasGainMap(data) else { throw Failure.missingGainMap }
        return data
    }

    private static func sourceWithMap(_ data: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let map = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap)
                as? [CFString: Any],
              let pixels = map[kCGImageAuxiliaryDataInfoData] as? Data, !pixels.isEmpty,
              map[kCGImageAuxiliaryDataInfoDataDescription] != nil,
              map[kCGImageAuxiliaryDataInfoMetadata] != nil else { return nil }
        return source
    }

    static func hasGainMap(_ data: Data) -> Bool {
        sourceWithMap(data) != nil
    }

    static func readHDR(_ data: Data) -> CGImage? {
        let options = [kCGImageSourceDecodeRequest: kCGImageSourceDecodeToHDR] as CFDictionary
        guard let source = sourceWithMap(data),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.contentHeadroom > 1 else { return nil }
        return image
    }

    static func sdrPreview(_ image: CGImage, knownSDR: Bool = false) throws -> CGImage {
        let peak: Float = knownSDR ? 1 : try headroom(image)
        let input = max(1, image.contentHeadroom) == peak ? image : CGImageCreateCopyWithContentHeadroom(peak, image)
        guard let input,
              let target = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: displayP3,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure.encoding
        }
        target.setBlendMode(.copy)
        target.draw(input, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = target.makeImage() else { throw Failure.encoding }
        return result
    }
}
