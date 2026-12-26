import AppKit
import CoreText

// One document per axis, cropped only in memory. Both builds see the same
// viewport positions. The stride is measured against the full selection.
@main enum ScrollReplay {
    static let extent = 1000, breadth = 768, steps = 20
    static let percentages = [50, 70, 80, 85, 90, 95]

    static func document(horizontal: Bool, periodic: Bool = false) -> CGImage {
        let length = periodic ? extent + 40 : extent + steps * extent * percentages.max()! / 100
        let ctx = Images.bitmap(horizontal ? length : breadth, horizontal ? breadth : length)!
        if horizontal {
            // Rotate the exact same layout so feature density is comparable.
            ctx.translateBy(x: CGFloat(length), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int) {
            ctx.setFillColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                             blue: CGFloat(rgb & 255) / 255, alpha: 1)
            ctx.fill(CGRect(x: x, y: length - y - h, width: w, height: h))
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 17, nil)
        let labels = ["Delta", "Harbor", "Grove", "Canyon", "Peak", "Meadow", "River"]
        let colors = [0x126F72, 0x516EA8, 0xBD6727, 0x78589A]
        var state: UInt32 = 0x258A
        func value() -> Int {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Int(state >> 16)
        }
        box(0, 0, breadth, length, 0xFFFFFF)
        for row in 0..<(length / 40) {
            let y = row * 40
            if periodic {
                box(32, y + 7, 420, 21, 0x265184)
                box(480, y + 16, 200, 8, 0x5A9F9C)
                continue
            }
            let score = value() % 1000, color = colors[value() % colors.count]
            if row % 8 == 0 { box(0, y, breadth, 40, 0xDBE8F4) }
            else if row % 2 == 1 { box(0, y, breadth, 40, 0xF2F5F8) }
            let name = labels[value() % labels.count]
            let text = String(format: "%04d", row) + "   \(name)   \(score) units"
            let attrs = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            let line = NSAttributedString(string: text, attributes: attrs)
            ctx.textPosition = CGPoint(x: 24, y: length - y - 26)
            CTLineDraw(CTLineCreateWithAttributedString(line), ctx)
            box(316, y + 12, 20 + score / 4, 16, color)
            for i in 0..<18 {
                let h = 3 + value() % 26
                box(596 + 8 * i, y + 34 - h, 6, h, color)
            }
        }
        return ctx.makeImage()!
    }

    static func crop(_ page: CGImage, _ offset: Int, _ count: Int = extent) -> CGImage {
        let horizontal = page.width > page.height
        let rect = horizontal ? CGRect(x: offset, y: 0, width: count, height: breadth)
                              : CGRect(x: 0, y: offset, width: breadth, height: count)
        return page.cropping(to: rect)!
    }

    static func rgba(_ image: CGImage) -> CGContext {
        let ctx = Images.bitmap(image.width, image.height)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx
    }

    static func samePixels(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        let lhs = rgba(a), rhs = rgba(b)
        return withExtendedLifetime((lhs, rhs)) {
            for row in 0..<a.height {
                if memcmp(lhs.data! + row * lhs.bytesPerRow, rhs.data! + row * rhs.bytesPerRow, a.width * 4) != 0 {
                    return false
                }
            }
            return true
        }
    }

    static func seeded(_ frame: CGImage, _ horizontal: Bool) throws -> ScrollStrip {
        let strip = ScrollStrip(horizontal: horizontal)
        guard try strip.append(frame), strip.length == extent else { throw SnapError("Bad initial frame") }
        return strip
    }

    static func replay(_ page: CGImage, _ horizontal: Bool, _ percent: Int) throws -> Bool {
        let shift = extent * percent / 100
        // Materialize viewports before timing so a horizontal crop doesn't
        // retain a 20,000-pixel row stride from its synthetic source.
        let frames = (0...steps).map { rgba(crop(page, $0 * shift)).makeImage()! }
        var acceptedCount = 0, exact = 0, missed = 0, incorrect = 0
        var times = [Double]()
        // Restart each pair at its true origin. A missed frame in one version
        // must not silently increase the tested distance of all subsequent pairs.
        for i in 0..<steps {
            let strip = try seeded(frames[i], horizontal)
            let start = DispatchTime.now().uptimeNanoseconds
            let accepted = try strip.append(frames[i + 1])
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            if accepted { acceptedCount += 1 }
            let count = extent + (accepted ? shift : 0)
            let result = try strip.result()
            if strip.length != count || strip.unchanged || !samePixels(result, crop(page, i * shift, count)) {
                incorrect += 1
            } else if accepted { exact += 1 }
            else { missed += 1 }
        }

        // Also exercise accumulated seams without resetting the anchor.
        let strip = try seeded(frames[0], horizontal)
        var expected = extent, invalid = false
        for i in 1...steps {
            if try strip.append(frames[i]) { expected = extent + i * shift }
            if strip.length != expected { invalid = true }
        }
        let output = try strip.result()
        if !samePixels(output, crop(page, 0, expected)) { invalid = true }
        let goal = extent + steps * shift
        let status = invalid ? "incorrect" : (expected == goal ? "exact" : "incomplete")
        times.sort()
        let median = (times[steps / 2 - 1] + times[steps / 2]) / 2
        let axis = horizontal ? "H" : "V"
        print("\(axis) \(percent)%  accepted=\(acceptedCount) exact=\(exact) missed=\(missed) incorrect=\(incorrect)  " +
              "append_ms=\(String(format: "%.3f", median))  strip=\(strip.length)/\(goal) \(status)")
        return incorrect == 0 && !invalid
    }

    static func controls(_ page: CGImage, _ horizontal: Bool) throws -> Bool {
        let periodic = document(horizontal: horizontal, periodic: true)
        let tests = [
            ("unchanged", crop(page, 500), crop(page, 500)),
            ("unrelated", crop(page, 500), crop(page, 7400)),
            ("reverse", crop(page, 500), crop(page, 0)),
            ("periodic", crop(periodic, 0), crop(periodic, 17))
        ]
        var failures = [String]()
        for (name, first, next) in tests {
            let strip = try seeded(first, horizontal)
            let accepted = try strip.append(next)
            let result = try strip.result()
            if accepted || strip.unchanged != (name == "unchanged") || strip.length != extent || !samePixels(first, result) {
                failures.append(name)
            }
        }
        print("\(horizontal ? "H" : "V") controls=\(tests.count - failures.count)/\(tests.count) failed=\(failures)")
        return failures.isEmpty
    }

    static func main() throws {
        print("Selection \(extent) × \(breadth) px along/across, \(steps) independent pairs and one continuous strip per row.")
        print("Median append time excludes the initial frame, final assembly and RGBA verification.")
        var ok = true
        for horizontal in [false, true] {
            let page = document(horizontal: horizontal)
            let warmup = try seeded(crop(page, 0), horizontal)
            _ = try warmup.append(crop(page, 500))
            for percent in percentages {
                if try !autoreleasepool(invoking: { try replay(page, horizontal, percent) }) { ok = false }
            }
            if try !controls(page, horizontal) { ok = false }
        }
        if !ok { exit(1) }
    }
}
