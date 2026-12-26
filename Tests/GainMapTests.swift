import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum GainMapTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    @MainActor static func run() async throws {
        let input = try fixture()
        let sdr = try GainMap.sdrPreview(input)
        let preview = try samples(sdr)
        guard sdr.width == input.width, sdr.height == input.height,
              sdr.bitsPerComponent == 8, sdr.contentHeadroom <= 1,
              preview[0] > 0, preview[0] < preview[1],
              preview[1] < preview[2], preview[2] < preview[3], preview[3] <= 1.01 else {
            throw Failure("SDR preview lost highlight detail: \(preview)")
        }
        // A selection that excludes the bright band still inherits headroom 4.
        guard let tagged = CGImageCreateCopyWithContentHeadroom(4, input),
              let crop = CaptureRaster.crop(tagged, to: CGRect(x: 0, y: 0, width: 380, height: input.height)),
              crop.bitsPerComponent == 16 else {
            throw Failure("Couldn’t create an SDR crop")
        }
        guard try GainMap.softwarePeak(input) > 3.9, try GainMap.softwarePeak(crop) <= 1.01 else {
            throw Failure("Software brightness measurement ignored selected pixels")
        }
        let lastRow = try fixture(onlyLastRow: true)
        guard try GainMap.softwarePeak(lastRow) > 3.9 else { throw Failure("Missed the last strip") }
        let ordinary = try StillImage(crop)
        guard !ordinary.hdrFailed, ordinary.heic == nil, ordinary.base.bitsPerComponent == 8,
              try ordinary.shot().suffix == "png" else { throw Failure("SDR crop changed format") }
        for image in [sdr, crop, try fixture(peak: 1.002)] {
            do {
                _ = try GainMap.encode(image)
                throw Failure("SDR content incorrectly produced a gain map")
            } catch GainMap.Failure.noHighlights {}
        }
        let plain = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(plain, UTType.heic.identifier as CFString, 1, nil) else {
            throw Failure("No HEIC destination")
        }
        CGImageDestinationAddImage(writer, sdr, nil)
        guard CGImageDestinationFinalize(writer) else {
            guard ProcessInfo.processInfo.environment["SNAPLET_HEADLESS"] == "1" else {
                throw Failure("The system HEIC encoder failed on an ordinary SDR image")
            }
            print("SKIP gain map round trip (restricted host cannot encode even SDR HEIC)")
            return
        }
        guard !GainMap.hasGainMap(plain as Data), GainMap.readHDR(plain as Data) == nil else {
            throw Failure("Plain HEIC was reported as HDR")
        }
        let original = try StillImage(input).shot()
        let data = original.original
        guard original.isHDR, original.suffix == "heic", try original.export(.heic) == data,
              try original.compatiblePNG().prefix(4) == Data([0x89,0x50,0x4e,0x47]),
              let exported = Images.read(try original.export(.jpg)), exported.width == input.width else {
            throw Failure("HDR export or compatible copy failed")
        }
        try await roundTripHistory(original)
        guard GainMap.hasGainMap(data), let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.heic.identifier as CFString,
              let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap)
                as? [CFString: Any],
              let pixels = info[kCGImageAuxiliaryDataInfoData] as? Data, !pixels.isEmpty,
              info[kCGImageAuxiliaryDataInfoMetadata] != nil,
              let base = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let hdr = GainMap.readHDR(data) else { throw Failure("Invalid HEIC or missing ISO gain map") }
        let low = try samples(base), high = try samples(hdr)
        guard base.width == input.width, base.height == input.height, base.contentHeadroom <= 1,
              hdr.width == input.width, hdr.height == input.height, hdr.contentHeadroom > 3,
              low[0] > 0, low[0] < low[1], low[1] < low[2], low[2] < low[3], low[3] <= 1.01,
              abs(high[0] - 0.18) < 0.06, abs(high[1] - 0.8) < 0.1,
              abs(high[2] - 1) < 0.1, abs(high[3] - 4) < 0.4 else {
            throw Failure("Gain map round trip changed the image: SDR \(low), HDR \(high)")
        }
        print("PASS ISO gain map HEIC \(hdr.width)×\(hdr.height), headroom \(hdr.contentHeadroom), SDR \(low), HDR \(high)")
    }

    @MainActor private static func roundTripHistory(_ shot: Shot) async throws {
        let key = "Snaplet-gain-map-" + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let defaults = UserDefaults(suiteName:key)!
        defer {
            defaults.removePersistentDomain(forName:key)
            try? FileManager.default.removeItem(at:directory)
        }
        defaults.set(1,forKey:"historyDays")
        let writer = History(directory:directory,defaults:defaults)
        try writer.add(shot)
        let reader = History(directory:directory,defaults:defaults)
        try await reader.load()
        guard reader.items.count == 1, let saved = reader.items.first, saved.id == shot.id,
              saved.isHDR, try saved.export(.heic) == shot.original else {
            throw Failure("History did not preserve the original HEIC")
        }
        try reader.remove(shot.id)
        let file = directory.appendingPathComponent(shot.id.uuidString + ".heic")
        guard !FileManager.default.fileExists(atPath:file.path) else { throw Failure("HEIC left on disk") }
    }

    // Uneven dimensions catch accidental size changes when the map is subsampled.
    // Supply actual half-float pixels without any metadata hint about brightness.
    private static func fixture(peak: Float16 = 4, onlyLastRow: Bool = false) throws -> CGImage {
        let w = 513, h = onlyLastRow ? 1023 : 179
        let levels: [Float16] = [0.18, 0.8, 1, peak]
        let row = (0..<w).map { x -> SIMD4<Float16> in
            let value = levels[4 * x / w]
            return SIMD4(value, value, value, 1)
        }
        let pixels = row.withUnsafeBytes { bytes -> Data in
            var data = Data(capacity: bytes.count * h)
            if onlyLastRow { data.append(Data(count: bytes.count * (h - 1))) }
            for _ in 0..<(onlyLastRow ? 1 : h) { data.append(contentsOf: bytes) }
            return data
        }
        let info: CGBitmapInfo = [.byteOrder16Little, .floatComponents,
                                  CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64,
                                  bytesPerRow: 8 * w, space: linear, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure("Couldn’t create the HDR fixture")
        }
        return image
    }

    private static func samples(_ image: CGImage) throws -> [Float] {
        let info: CGBitmapInfo = [.byteOrder32Little, .floatComponents,
                                  CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 32,
                                      bytesPerRow: 0, space: linear, bitmapInfo: info.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: SIMD4<Float>.self) else {
            throw Failure("Couldn’t sample linear pixels")
        }
        context.setBlendMode(.copy)
        _ = context.setEDRTargetHeadroom(0)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return withExtendedLifetime(context) {
            (0..<4).map { pixels[image.width * (2 * $0 + 1) / 8].x }
        }
    }
}
