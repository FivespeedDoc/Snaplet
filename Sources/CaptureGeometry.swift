import CoreGraphics
import Foundation

enum CaptureAspect {
    case free, wide, standard

    var title: String {
        switch self {
        case .free: return L("自由", "Free")
        case .wide: return "16:9"
        case .standard: return "4:3"
        }
    }

    var next: Self {
        switch self {
        case .free: return .wide
        case .wide: return .standard
        case .standard: return .free
        }
    }

    var units: CGSize? {
        switch self {
        case .free: return nil
        case .wide: return CGSize(width: 16, height: 9)
        case .standard: return CGSize(width: 4, height: 3)
        }
    }
}

/// Geometry only, retained in memory. A repeat captures a new image on the
/// original display without falling back to a different monitor or rescaling.
struct CaptureRegion: Equatable {
    let displayID: CGDirectDisplayID
    let grid: CaptureGeometry
    let rect: CGRect

    func matches(displayID: CGDirectDisplayID?, points: CGSize, pixels: CGSize) -> Bool {
        self.displayID == displayID && grid.points == points && grid.pixels == pixels
    }
}

/// A single display. AppKit events are local points measured from the bottom left.
/// All pixel rectangles use the frozen image's actual, top-left based pixel grid.
struct CaptureGeometry: Equatable {
    let points: CGSize
    let pixels: CGSize

    init(points: CGSize, pixels: CGSize) {
        precondition(points.width > 0 && points.height > 0 && pixels.width >= 1 && pixels.height >= 1)
        self.points = points
        self.pixels = pixels
    }

    private var sx: CGFloat { pixels.width / points.width }
    private var sy: CGFloat { pixels.height / points.height }

    // Quartz window frames are relative to the top of the primary display, even
    // when the mouse is on a monitor to its left, above it, or of another scale.
    static func appKitFrame(_ quartz: CGRect, primary: CGRect) -> CGRect {
        CGRect(x: primary.minX + quartz.minX, y: primary.maxY - quartz.maxY,
               width: quartz.width, height: quartz.height)
    }

    private func projected(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x * sx, 0), pixels.width),
                y: min(max((points.height - point.y) * sy, 0), pixels.height))
    }

    func sample(at point: CGPoint) -> CGPoint {
        let p = projected(point)
        return CGPoint(x: min(floor(p.x), pixels.width - 1),
                       y: min(floor(p.y), pixels.height - 1))
    }

    /// Round both edges, not the width. This also keeps consecutive crops adjacent.
    func selection(from start: CGPoint, to end: CGPoint, square: Bool, aspect: CaptureAspect = .free) -> CGRect? {
        let a = projected(start)
        let b = projected(end)
        let x = a.x.rounded(), y = a.y.rounded()
        var dx = b.x.rounded() - x, dy = b.y.rounded() - y
        if let unit = square ? CGSize(width: 1, height: 1) : aspect.units {
            guard dx != 0 || dy != 0 else { return nil }
            let left = end.x < start.x || (end.x == start.x && x > pixels.width / 2)
            let up = end.y > start.y || (end.y == start.y && y > pixels.height / 2)
            // Scale by an integer so even edge-clamped frames keep their exact pixel ratio.
            let units = max(1, max(abs(dx) / unit.width, abs(dy) / unit.height).rounded())
            let availableX = floor((left ? x : pixels.width - x) / unit.width)
            let availableY = floor((up ? y : pixels.height - y) / unit.height)
            let count = min(units, availableX, availableY)
            dx = (left ? -1 : 1) * unit.width * count
            dy = (up ? -1 : 1) * unit.height * count
        }
        guard dx != 0, dy != 0 else { return nil }
        return CGRect(x: x, y: y, width: dx, height: dy).standardized
    }

    /// ScreenCaptureKit sourceRect for the display which owns this selection.
    func sourceRect(_ pixelRect: CGRect) -> CGRect {
        CGRect(x: pixelRect.minX / sx, y: pixelRect.minY / sy,
               width: pixelRect.width / sx, height: pixelRect.height / sy)
    }

    func viewRect(_ pixelRect: CGRect) -> CGRect {
        var rect = sourceRect(pixelRect)
        rect.origin.y = points.height - rect.maxY
        return rect
    }

    /// Only edges that moved need a new veil. Include the full 12 pt corner
    /// marks plus their strokes. On tiny selections all four marks can resize.
    static func dragDamage(from old: CGRect, to new: CGRect) -> [CGRect] {
        guard old != new else { return [] }
        if !old.intersects(new) || min(old.width, old.height, new.width, new.height) < 36 {
            return [old, new].map { $0.insetBy(dx: -3, dy: -3) }
        }
        let bounds = old.union(new)
        var damage = [CGRect]()
        for (a, b) in [(old.minX, new.minX), (old.maxX, new.maxX)] where a != b {
            let strip = CGRect(x: min(a, b), y: bounds.minY, width: abs(a - b), height: bounds.height)
            damage.append(strip.insetBy(dx: -15, dy: -3))
        }
        for (a, b) in [(old.minY, new.minY), (old.maxY, new.maxY)] where a != b {
            let strip = CGRect(x: bounds.minX, y: min(a, b), width: bounds.width, height: abs(a - b))
            damage.append(strip.insetBy(dx: -3, dy: -15))
        }
        return damage
    }
}

enum CaptureRaster {
    private static let rgba = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Draw into a 1×1 sRGB target so Display P3 and BGRA frames give the same
    /// hexadecimal notation without copying an entire screen into a byte array.
    final class Sampler {
        private let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                        bytesPerRow: 4, space: srgb, bitmapInfo: rgba)

        init() { context?.setBlendMode(.copy) }

        func hex(in image: CGImage, at pixel: CGPoint) -> String? {
            guard let sample = image.cropping(to: CGRect(origin: pixel, size: CGSize(width: 1, height: 1))),
                  let context, let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return withExtendedLifetime(context) {
                String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
            }
        }
    }

    static func hex(in image: CGImage, at pixel: CGPoint) -> String? {
        Sampler().hex(in: image, at: pixel)
    }

    /// CGImage.cropping retains the original display allocation. Detach small
    /// selections so a history entry holds only the pixels the user selected.
    static func crop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard !rect.isEmpty, bounds.contains(rect), rect == rect.integral else { return nil }
        if bounds == rect { return image }
        // Re-rendering through the 8-bit path clips EDR before gain-map
        // generation. The HDR crop lives only until background encoding.
        if image.bitsPerComponent > 8 || image.bitmapInfo.contains(.floatComponents) {
            return image.cropping(to:rect)
        }
        guard let clipped = image.cropping(to: rect),
              let context = CGContext(data: nil, width: clipped.width, height: clipped.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? srgb, bitmapInfo: rgba) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(clipped, in: CGRect(origin: .zero, size: rect.size))
        return context.makeImage()
    }
}
