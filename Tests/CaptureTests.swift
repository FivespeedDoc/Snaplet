import CoreGraphics
import Foundation

enum CaptureTests {
    static func run() throws {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let retina = CaptureGeometry(points: main.size, pixels: CGSize(width: 2880, height: 1800))
        let a = CGPoint(x: 10.5, y: 820.5), b = CGPoint(x: 40.5, y: 799)
        let crop = CGRect(x: 21, y: 159, width: 60, height: 43)
        precondition(retina.selection(from: a, to: b, square: false) == crop)
        precondition(retina.selection(from: b, to: a, square: false) == crop)
        precondition(retina.selection(from: a, to: a, square: false) == nil)
        precondition(retina.sourceRect(crop) == CGRect(x: 10.5, y: 79.5, width: 30, height: 21.5))
        precondition(retina.viewRect(crop) == CGRect(x: 10.5, y: 799, width: 30, height: 21.5))
        precondition(retina.sample(at: CGPoint(x: 1440, y: 0)) == CGPoint(x: 2879, y: 1799))
        precondition(retina.sample(at: CGPoint(x: -50, y: 901)) == .zero)
        precondition(retina.selection(from: .zero, to: CGPoint(x: 1700, y: 950), square: false)
                     == CGRect(origin: .zero, size: retina.pixels))
        precondition(retina.selection(from: b, to: CGPoint(x: -200, y: 798), square: true)
                     == CGRect(x: 0, y: 202, width: 81, height: 81))

        let remembered = CaptureRegion(displayID: 37, grid: retina, rect: crop)
        precondition(remembered.matches(displayID: 37, points: main.size, pixels: retina.pixels))
        precondition(!remembered.matches(displayID: nil, points: main.size, pixels: retina.pixels))
        precondition(!remembered.matches(displayID: 9, points: main.size, pixels: retina.pixels))
        precondition(!remembered.matches(displayID: 37, points: main.size, pixels: main.size))
        precondition(!remembered.matches(displayID: 37, points: retina.pixels, pixels: retina.pixels))

        precondition(CaptureAspect.free.next == .wide && CaptureAspect.wide.next == .standard)
        precondition(CaptureAspect.standard.next == .free)
        let start = CGPoint(x: 720, y: 450), far = CGPoint(x: -200, y: 1700)
        let wide = retina.selection(from: start, to: far, square: false, aspect: .wide)!
        precondition(wide == CGRect(x: 0, y: 90, width: 1440, height: 810))
        let standard = retina.selection(from: start, to: far, square: false, aspect: .standard)!
        precondition(standard == CGRect(x: 240, y: 0, width: 1200, height: 900))
        let overridden = retina.selection(from: start, to: far, square: true, aspect: .wide)!
        precondition(overridden == CGRect(x: 540, y: 0, width: 900, height: 900))
        precondition(retina.selection(from: start, to: start, square: false, aspect: .wide) == nil)
        let horizontal = retina.selection(from: .zero, to: CGPoint(x: 80, y: 0), square: false, aspect: .wide)!
        precondition(horizontal == CGRect(x: 0, y: 1710, width: 160, height: 90))
        for x in [-400, 1, 678, 720, 1440, 1550] {
            for y in [-39, 0, 389, 451, 790, 1600] {
                let point = CGPoint(x: x, y: y)
                for aspect in [CaptureAspect.wide, .standard] {
                    let chosen = retina.selection(from: start, to: point, square: false, aspect: aspect)!
                    let units = aspect.units!
                    precondition(chosen == chosen.integral && CGRect(origin: .zero, size: retina.pixels).contains(chosen))
                    precondition(chosen.width * units.height == chosen.height * units.width)
                }
            }
        }

        // Quartz top-left coordinates on an external 1× screen above and to the left.
        let external = CGRect(x: -1920, y: 900, width: 1920, height: 1080)
        let window = CGRect(x: -1840, y: -1030, width: 1200, height: 800)
        let global = CaptureGeometry.appKitFrame(window, primary: main)
        precondition(global == CGRect(x: -1840, y: 1130, width: 1200, height: 800))
        let native = CaptureGeometry(points: external.size, pixels: external.size)
        let relative = global.offsetBy(dx: -external.minX, dy: -external.minY)
        precondition(native.viewRect(CGRect(x: 80, y: 50, width: 1200, height: 800)) == relative)
        let below = CGRect(x: 10, y: 910, width: 240, height: 40)
        precondition(CaptureGeometry.appKitFrame(below, primary: main) == CGRect(x: 10, y: -50, width: 240, height: 40))

        // Backing dimensions are read from the image, including nonintegral scaling.
        let scaled = CaptureGeometry(points: CGSize(width: 800, height: 600), pixels: CGSize(width: 1200, height: 900))
        let left = scaled.selection(from: .zero, to: CGPoint(x: 1, y: 600), square: false)!
        let right = scaled.selection(from: CGPoint(x: 1, y: 600), to: CGPoint(x: 800, y: 0), square: false)!
        precondition(left.maxX == right.minX && left.width + right.width == 1200)

        let rgba: [UInt8] = [
            250, 12, 66, 255,   0, 255, 0, 255,   0, 0, 255, 255,
            5, 5, 5, 255,       255, 0, 0, 255,   17, 34, 51, 255
        ]
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        let image = CGImage(width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        precondition(CaptureRaster.hex(in: image, at: .zero) == "#FA0C42")
        let clipped = CaptureRaster.crop(image, to: CGRect(x: 1, y: 0, width: 2, height: 2))!
        precondition(clipped.width == 2 && clipped.height == 2)
        precondition(CaptureRaster.hex(in: clipped, at: .zero) == "#00FF00")
        precondition(CaptureRaster.hex(in: clipped, at: CGPoint(x: 1, y: 1)) == "#112233")
        precondition(CaptureRaster.crop(image, to: CGRect(x: -1, y: 0, width: 2, height: 2)) == nil)
        precondition(CaptureRaster.crop(image, to: .zero) == nil)
        let sampler = CaptureRaster.Sampler()
        precondition(sampler.hex(in: image, at: .zero) == "#FA0C42")
        precondition(sampler.hex(in: clipped, at: .zero) == "#00FF00")
        precondition(sampler.hex(in: clipped, at: CGPoint(x: 2, y: 0)) == nil)
        precondition(sampler.hex(in: image, at: CGPoint(x: 2, y: 0)) == "#0000FF")

        // During a drag, the unchanged interior stays clean and both the old
        // and new corner strokes are invalidated, including reversed drags.
        let old = CGRect(x: 280, y: 120, width: 900, height: 580)
        let new = CGRect(x: 280, y: 116, width: 906, height: 584)
        let dirty = CaptureGeometry.dragDamage(from: old, to: new)
        precondition(dirty == CaptureGeometry.dragDamage(from: new, to: old))
        precondition(CaptureGeometry.dragDamage(from: old, to: old).isEmpty)
        precondition(dirty.reduce(0) { $0 + $1.width * $1.height } < old.width * old.height / 8)
        for point in [CGPoint(x: old.maxX - 12, y: old.maxY), CGPoint(x: new.maxX, y: old.minY),
                      CGPoint(x: new.minX, y: new.minY + 12), CGPoint(x: old.midX, y: old.minY)] {
            precondition(dirty.contains { $0.contains(point) })
        }
        let tiny = CGRect(x: old.minX, y: old.minY, width: 2, height: 3)
        precondition(CaptureGeometry.dragDamage(from: tiny, to: old).contains { $0.contains(old) })

        let instructions = "Select text or a QR code   ·   Space Select window   ·   R Aspect ratio   ·   ⇧ Square   ·   C Pick color   ·   Esc Cancel"
        let narrow = CGRect(x: 0, y: 0, width: 340, height: 480)
        let singleLine = CaptureHint(instructions, in: main, top: false)
        let wrapped = CaptureHint(instructions, in: narrow, top: true)
        precondition(singleLine.badge.height == 34 && main.contains(singleLine.badge))
        precondition(wrapped.badge.height > singleLine.badge.height && narrow.contains(wrapped.badge))
        precondition(wrapped.badge.contains(wrapped.textFrame))
    }
}
