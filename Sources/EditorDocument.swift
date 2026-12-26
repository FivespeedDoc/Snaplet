import AppKit
import CoreText

enum EditorBackground: Int, CaseIterable, Codable {
    case none, white, graphite, mint, iris, peach

    var name: String {
        switch self {
        case .none: return L("无背景", "No Background")
        case .white: return L("白色", "White")
        case .graphite: return L("石墨", "Graphite")
        case .mint: return L("薄荷", "Mint")
        case .iris: return L("鸢尾", "Iris")
        case .peach: return L("蜜桃", "Peach")
        }
    }

    var colors: [CGColor] {
        let stops: [Int]
        switch self {
        case .none: return []
        case .white: stops = [0xFFFFFF, 0xFFFFFF]
        case .graphite: stops = [0x364153, 0x151922]
        case .mint: stops = [0xCBF5DE, 0x68CFC1, 0x468EA8]
        case .iris: stops = [0xF4D6FA, 0xA7A8F7, 0x667AC6]
        case .peach: stops = [0xFFF0BA, 0xFFB493, 0xE388A9]
        }
        return stops.map { value in
            CGColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
}

struct EditorFrame: Equatable, Codable {
    var background: EditorBackground = .none
    var padding: CGFloat = 0.06
    var radius: CGFloat = 0.022
}

struct EditorAnnotation {
    enum Shape: Codable {
        case arrow(CGPoint, CGPoint)
        case rectangle(CGRect)
        case pen([CGPoint])
        case highlight(CGRect)
        case text(CGPoint, String)
        case number(CGPoint, Int)
        case mosaic(CGRect)
        case cover(CGRect)
    }

    let shape: Shape
    let ink: NSColor
    let width: CGFloat
    private(set) var mosaicSample: CGImage?

    // Materialize just the low-resolution sample once per gesture update.
    // CGImage cropping takes top-left coordinates. All other geometry is bottom-left.
    static func pixelated(_ rect: CGRect, source: CGImage, width: CGFloat) -> EditorAnnotation? {
        let block = max(width * 3.5, 1)
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let region = rect.integral.intersection(bounds)
        guard !region.isEmpty else { return nil }
        let crop = CGRect(x: region.minX, y: bounds.height - region.maxY, width: region.width, height: region.height)
        let w = max(1, Int(region.width / block))
        let h = max(1, Int(region.height / block))
        guard let part = source.cropping(to: crop), let context = EditorDocument.bitmap(width: w, height: h) else { return nil }
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let sample = context.makeImage() else { return nil }
        var mark = EditorAnnotation(shape: .mosaic(region), ink: .black, width: width)
        mark.mosaicSample = sample
        return mark
    }

    var isCover: Bool {
        if case .cover = shape { return true }
        return false
    }

    func draw(in context: CGContext, bounds: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(ink.cgColor)
        context.setFillColor(ink.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(width)

        switch shape {
        case let .arrow(start, tip):
            let dx = tip.x - start.x, dy = tip.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return }
            let head = min(length * 0.75, width * 4.8)
            let ux = dx / length * head, uy = dy / length * head
            let neck = CGPoint(x: tip.x - 0.72 * ux, y: tip.y - 0.72 * uy)
            context.move(to: start)
            context.addLine(to: neck)
            context.strokePath()
            context.move(to: tip)
            context.addLine(to: CGPoint(x: tip.x - ux + 0.47 * uy, y: tip.y - uy - 0.47 * ux))
            context.addLine(to: CGPoint(x: tip.x - 0.62 * ux, y: tip.y - 0.62 * uy))
            context.addLine(to: CGPoint(x: tip.x - ux - 0.47 * uy, y: tip.y - uy + 0.47 * ux))
            context.closePath()
            context.fillPath()
        case let .rectangle(rect):
            context.stroke(rect)
        case let .pen(points):
            guard let first = points.first else { return }
            if points.count == 1 {
                context.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
            } else {
                context.addLines(between: points)
                context.strokePath()
            }
        case let .highlight(rect):
            context.setAlpha(0.36)
            context.fill(rect)
        case let .text(anchor, text):
            let line = makeLine(text, size: width * 7, color: ink)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let length = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            let x = max(bounds.minX, min(anchor.x, bounds.maxX - length))
            let y = max(bounds.minY + descent, anchor.y - ascent)
            context.setShadow(offset: .zero, blur: width * 0.65, color: CGColor(gray: 0, alpha: 0.35))
            draw(line, at: CGPoint(x: x, y: y), in: context)
        case let .number(point, value):
            let radius = max(width * 4.2, width * (2.0 + CGFloat(String(value).count) * 1.3))
            let center = CGPoint(x: min(max(point.x, bounds.minX + radius), bounds.maxX - radius),
                                 y: min(max(point.y, bounds.minY + radius), bounds.maxY - radius))
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            let light = (ink.usingColorSpace(.genericGray)?.whiteComponent ?? 0) > 0.72
            let foreground: NSColor = light ? .black : .white
            context.fillEllipse(in: rect)
            context.setLineWidth(max(width * 0.35, 1))
            context.setStrokeColor(foreground.withAlphaComponent(0.8).cgColor)
            context.strokeEllipse(in: rect)
            let line = makeLine(String(value), size: width * 4.6, color: foreground)
            let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            draw(line, at: CGPoint(x: center.x - box.midX, y: center.y - box.midY), in: context)
        case let .mosaic(rect):
            guard let sample = mosaicSample else { return }
            context.interpolationQuality = .none
            context.draw(sample, in: rect)
        case let .cover(rect):
            // Round out to full pixels and replace alpha as well as RGB.
            context.setShouldAntialias(false)
            context.setBlendMode(.copy)
            context.setFillColor(CGColor(gray: 0.085, alpha: 1))
            context.fill(rect.integral)
        }
    }

    private func makeLine(_ text: String, size: CGFloat, color: NSColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: color
        ]))
    }

    private func draw(_ line: CTLine, at position: CGPoint, in context: CGContext) {
        context.textMatrix = .identity
        context.textPosition = position
        CTLineDraw(line, context)
    }
}

/// All geometry stays in the original image's pixel coordinates, including after
/// multiple crops. Canvas zoom is only a display transform and never enters history.
struct EditorDocument {
    enum Change {
        case annotation(EditorAnnotation)
        case crop(CGRect)
        case frame(EditorFrame)
    }

    let image: CGImage
    private(set) var history: [Change] = []
    private var future: [Change] = []
    // Keep layout queries constant-time during drags, including after undo/redo.
    // Only the edit list is persisted. These small snapshots contain no images.
    private struct Layout {
        var crop: CGRect
        var frame = EditorFrame()
        var nextNumber = 1
    }
    private var layouts: [Layout] = []
    // An undo can return to a saved revision. A new edit on an older revision
    // invalidates a saved redo branch, even if both branches have the same depth.
    private var savedDepth: Int? = 0
    var hasUnsavedChanges: Bool { savedDepth != history.count }

    mutating func markSaved() { savedDepth = history.count }

    init(image: CGImage) { self.image = image }

    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    private var sourceBounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }
    var crop: CGRect { layouts.last?.crop ?? sourceBounds }
    var frame: EditorFrame { layouts.last?.frame ?? EditorFrame() }
    var nextNumber: Int { layouts.last?.nextNumber ?? 1 }

    var outputRect: CGRect {
        let area = crop, style = frame
        guard style.background != .none else { return area }
        let inset = (min(area.width, area.height) * style.padding).rounded()
        return area.insetBy(dx: -inset, dy: -inset)
    }

    mutating func apply(_ change: Change) {
        switch change {
        case let .crop(selection):
            let rect = crop.intersection(selection.integral)
            guard !rect.isEmpty, rect != crop else { return }
            append(.crop(rect))
        case let .frame(style):
            guard style != frame else { return }
            append(change)
        case .annotation:
            append(change)
        }
        if let savedDepth, savedDepth >= history.count { self.savedDepth = nil }
        future.removeAll()
    }

    private mutating func append(_ change: Change) {
        var layout = layouts.last ?? Layout(crop: sourceBounds)
        switch change {
        case .crop(let rect): layout.crop = rect
        case .frame(let style): layout.frame = style
        case .annotation(let mark):
            if case .number(_, let value) = mark.shape { layout.nextNumber = value + 1 }
        }
        history.append(change)
        layouts.append(layout)
    }

    mutating func undo() {
        if let last = history.popLast() {
            layouts.removeLast()
            future.append(last)
        }
    }

    mutating func redo() {
        if let last = future.popLast() { append(last) }
    }

    static func bitmap(width: Int, height: Int, sourceSpace: CGColorSpace? = nil) -> CGContext? {
        let fallback = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let space = sourceSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? fallback
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    func renderedImage() -> CGImage? {
        if history.isEmpty { return image }
        let rect = outputRect
        guard let context = Self.bitmap(width: Int(rect.width), height: Int(rect.height),
                                        sourceSpace: image.colorSpace) else { return nil }
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.interpolationQuality = .none
        draw(in: context)
        return context.makeImage()
    }

    func draw(in context: CGContext, preview: EditorAnnotation? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        let area = crop, style = frame, output = outputRect
        context.clip(to: output)
        if style.background != .none,
           let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                     colors: style.background.colors as CFArray, locations: nil) {
            context.drawLinearGradient(gradient, start: CGPoint(x: output.minX, y: output.maxY),
                                       end: CGPoint(x: output.maxX, y: output.minY), options: [])
            let radius = min(area.width, area.height) * style.radius
            let path = CGPath(roundedRect: area, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.saveGState()
            let blur = (output.width - area.width) * 0.34
            context.setShadow(offset: CGSize(width: 0, height: -blur / 4), blur: blur,
                              color: CGColor(gray: 0, alpha: 0.24))
            context.setFillColor(CGColor(gray: 0, alpha: 0.15))
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
            context.addPath(path)
            context.clip()
        } else {
            context.clip(to: area)
        }
        context.draw(image, in: sourceBounds)
        // Privacy masks always win, even over later mosaics sampled from the original.
        for cover in [false, true] {
            // Keep text and number positions fixed when a subsequent crop clips them.
            var originalBounds = sourceBounds
            for edit in history {
                switch edit {
                case let .crop(rect): originalBounds = rect
                case let .annotation(mark) where mark.isCover == cover:
                    mark.draw(in: context, bounds: originalBounds)
                default: break
                }
            }
            if let preview, preview.isCover == cover { preview.draw(in: context, bounds: area) }
        }
    }
}
