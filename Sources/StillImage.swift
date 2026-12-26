import CoreGraphics
import Foundation

// Store one HEIC original for every real HDR capture. Ordinary screens keep
// the same PNG history and user-selected autosave behavior as earlier builds.
struct StillImage {
    let base: CGImage
    let heic: Data?
    let hdrFailed: Bool

    init(_ image:CGImage) throws {
        guard image.bitsPerComponent > 8 else {
            base = image; heic = nil; hdrFailed = false
            return
        }
        do {
            let bytes = try GainMap.encode(image)
            guard let preview = Images.read(bytes) else { throw GainMap.Failure.encoding }
            base = preview; heic = bytes; hdrFailed = false
        } catch {
            if case GainMap.Failure.noHighlights = error { hdrFailed = false }
            else { hdrFailed = true }
            heic = nil
            base = try GainMap.sdrPreview(image, knownSDR: !hdrFailed)
        }
    }
    var hdrShot: Shot? { heic.map { Shot(image:base,original:$0,isHDR:true) } }
    func shot() throws -> Shot {
        if let hdrShot { return hdrShot }
        return try Shot(image:base,png:Images.data(base))
    }
}

extension Shot {
    func export(_ format:Format) throws -> Data {
        if isHDR ? format == .heic : format == .png { return original }
        guard let image = Images.read(original) else {
            throw SnapError(L("无法读取原始截图。","Couldn’t read the original capture."))
        }
        return try Images.data(image,format:format)
    }
}
