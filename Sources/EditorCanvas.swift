import AppKit

enum EditorTool: Int, CaseIterable {
    case arrow, rectangle, pen, highlight, text, number, mosaic, cover, crop

    var title: String {
        switch self {
        case .arrow: return L("箭头", "Arrow")
        case .rectangle: return L("矩形", "Rectangle")
        case .pen: return L("画笔", "Pen")
        case .highlight: return L("高亮", "Highlight")
        case .text: return L("文字", "Text")
        case .number: return L("序号", "Number")
        case .mosaic: return L("马赛克", "Pixelate")
        case .cover: return L("实色遮挡", "Redact")
        case .crop: return L("裁剪", "Crop")
        }
    }
    var symbol: String {
        ["arrow.up.right", "rectangle", "scribble", "highlighter", "textformat", "1.circle",
         "square.grid.3x3.fill", "rectangle.fill", "crop"][rawValue]
    }
    var key: String { ["a", "r", "p", "h", "t", "n", "m", "b", "x"][rawValue] }
    var hint: String {
        switch self {
        case .arrow: return L("拖动画箭头，按住 ⇧ 对齐方向", "Drag to draw. Hold ⇧ to snap.")
        case .rectangle: return L("拖动画框，按住 ⇧ 画正方形", "Drag to draw. Hold ⇧ for a square.")
        case .pen: return L("拖动画线", "Drag to draw a line.")
        case .highlight: return L("框选需要高亮的区域", "Drag to highlight an area.")
        case .text: return L("点按添加文字，按回车确认", "Click to type. Press Return to finish.")
        case .number: return L("点按标注下一个序号", "Click to add the next number.")
        case .mosaic: return L("敏感信息建议使用实色遮挡", "Use Redact for sensitive data.")
        case .cover: return L("框选并完全遮挡敏感信息", "Drag to cover sensitive data.")
        case .crop: return L("拖动裁剪，⌘Z 可还原", "Drag to crop. Press ⌘Z to undo.")
        }
    }
    var usesColor: Bool { self != .mosaic && self != .cover && self != .crop }
    var usesWidth: Bool { self != .highlight && self != .cover && self != .crop }
}

enum EditorZoom: Equatable {
    case fit, fitWidth, fitHeight, actual(CGFloat)

    static func initial(_ size: CGSize) -> EditorZoom {
        if size.height > size.width * 1.6 { return .fitWidth }
        if size.width > size.height * 3.5 { return .fitHeight }
        return .fit
    }
}

/// The transform maps original pixels into document-view points. On a Retina
/// display, 100% means one screen pixel per source pixel, not one AppKit point.
struct EditorTransform {
    let size: CGSize
    let scale: CGFloat
    let offset: CGPoint

    init(output: CGRect, viewport: CGSize, zoom: EditorZoom, backing: CGFloat) {
        let margin: CGFloat = 24
        let fitWidth = max(viewport.width - 2 * margin, 1) / output.width
        let fitHeight = max(viewport.height - 2 * margin, 1) / output.height
        switch zoom {
        case .fit: scale = min(fitWidth, fitHeight, 2)
        case .fitWidth: scale = min(fitWidth, 2)
        case .fitHeight: scale = min(fitHeight, 2)
        case .actual(let ratio): scale = ratio / backing
        }
        size = CGSize(width: max(viewport.width, ceil(output.width * scale + 2 * margin)),
                      height: max(viewport.height, ceil(output.height * scale + 2 * margin)))
        let x = (size.width - output.width * scale) / 2
        let y = (size.height - output.height * scale) / 2
        offset = CGPoint(x: (x * backing).rounded() / backing - output.minX * scale,
                         y: (y * backing).rounded() / backing - output.minY * scale)
    }

    func source(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    func canvas(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }

    // Include the entire pen stroke so Core Graphics rasterizes antialiased
    // joins exactly as it does on a full repaint.
    func previewBounds(_ mark: EditorAnnotation?, penBounds: CGRect) -> CGRect {
        guard let mark else { return .null }
        let area: CGRect
        switch mark.shape {
        case .pen:
            area = penBounds.insetBy(dx: -mark.width, dy: -mark.width)
        case let .arrow(a, b):
            // Include the entire arrowhead at any angle, even for short arrows.
            area = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
                .insetBy(dx: -mark.width * 6, dy: -mark.width * 6)
        case let .rectangle(rect): area = rect.insetBy(dx: -mark.width, dy: -mark.width)
        case let .cover(rect), let .mosaic(rect), let .highlight(rect): area = rect.integral
        case .number, .text: return CGRect(origin: .zero, size: size)
        }
        let projected = CGRect(origin: canvas(area.origin), size: CGSize(width: area.width * scale, height: area.height * scale))
        return projected.insetBy(dx: -2, dy: -2).integral
    }
}

@MainActor
final class EditorScrollView: NSScrollView {
    override func layout() {
        super.layout()
        (documentView as? EditorCanvas)?.updateLayout()
    }
}

@MainActor
final class EditorCanvas: NSView, NSTextFieldDelegate {
    private(set) var document: EditorDocument
    private(set) var tool: EditorTool = .arrow
    private(set) var zoom: EditorZoom
    var ink: NSColor = .systemRed
    var lineWidth: CGFloat = 4
    var onChange: (() -> Void)?

    private var transform: EditorTransform
    private var viewportSize: CGSize = .zero
    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }
    var ratio: CGFloat { transform.scale * backing }
    private var points: [CGPoint] = []
    private var penBounds: CGRect = .null
    private var preview: EditorAnnotation?
    private var previewBounds: CGRect { transform.previewBounds(preview, penBounds: penBounds) }
    private var selection: CGRect?
    private var input: NSTextField?
    private var anchor: CGPoint = .zero
    private var pendingText: String {
        guard let input else { return "" }
        return (input.currentEditor()?.string ?? input.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasUnsavedChanges: Bool {
        document.hasUnsavedChanges || !pendingText.isEmpty || preview != nil || selection != nil
    }

    func markSaved() {
        document.markSaved()
        onChange?()
    }

    var hint: String {
        if let rect = selection {
            let size = "\(Int(rect.width)) × \(Int(rect.height))"
            return L("\(size) 像素", "\(size) px")
        }
        return tool.hint
    }

    init(image: CGImage) {
        document = EditorDocument(image: image)
        zoom = .initial(document.outputRect.size)
        transform = EditorTransform(output: document.outputRect, viewport: .zero, zoom: zoom, backing: 2)
        super.init(frame: .zero)
        refreshLanguage()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    private var textPrompt: String { L("输入文字，回车确认", "Type and press Return") }

    func refreshLanguage() {
        setAccessibilityLabel(L("截图标注画布", "Screenshot annotation canvas"))
        input?.placeholderString = textPrompt
        positionInput()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLayout(force: true)
    }

    func updateLayout(force: Bool = false, reset: Bool = false, around anchorPoint: CGPoint? = nil) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView, viewport = clip.bounds.size
        guard viewport.width > 0, viewport.height > 0, force || viewport != viewportSize else { return }
        let initial = viewportSize == .zero
        let anchor = anchorPoint ?? CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        let source = transform.source(anchor)
        let delta = CGPoint(x: anchor.x - clip.bounds.minX, y: anchor.y - clip.bounds.minY)
        viewportSize = viewport
        transform = EditorTransform(output: document.outputRect, viewport: viewport, zoom: zoom, backing: backing)
        setFrameSize(transform.size)
        let projected = transform.canvas(source)
        var bounds = clip.bounds
        if initial || reset {
            bounds.origin = CGPoint(x: zoom == .fitHeight ? 0 : (frame.width - viewport.width) / 2,
                                    y: frame.height - viewport.height)
        } else {
            bounds.origin = CGPoint(x: projected.x - delta.x, y: projected.y - delta.y)
        }
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
        positionInput()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
        onChange?()
    }

    func restore(_ project: EditorDocument) {
        document = project
        zoom = .initial(project.outputRect.size)
        updateLayout(force: true, reset: true)
        onChange?()
    }

    func setZoom(_ value: EditorZoom, around point: CGPoint? = nil) {
        zoom = value
        updateLayout(force: true, reset: value == .fit, around: point)
    }

    func magnify(by factor: CGFloat, around point: CGPoint? = nil) {
        setZoom(.actual(min(8, max(0.01, ratio * factor))), around: point)
    }

    override func magnify(with event: NSEvent) {
        magnify(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    func selectTool(_ selected: EditorTool) {
        finishText()
        cancelGesture()
        tool = selected
        window?.makeFirstResponder(self)
        window?.invalidateCursorRects(for: self)
        onChange?()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = document.crop
        let region = CGRect(origin: transform.canvas(rect.origin),
                            size: CGSize(width: rect.width * transform.scale, height: rect.height * transform.scale))
        addCursorRect(region.intersection(visibleRect), cursor: tool == .text ? .iBeam : .crosshair)
    }

    func updateFrame(_ style: EditorFrame) {
        finishText()
        apply(.frame(style))
    }

    func stepHistory(redo: Bool) {
        finishText()
        cancelGesture()
        let before = document.outputRect
        if redo { document.redo() } else { document.undo() }
        documentChanged(from: before)
    }

    private func apply(_ edit: EditorDocument.Change) {
        let before = document.outputRect
        document.apply(edit)
        documentChanged(from: before)
    }

    private func documentChanged(from before: CGRect) {
        if before != document.outputRect {
            updateLayout(force: true, reset: true)
        } else {
            needsDisplay = true
            onChange?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()
        let area = document.outputRect
        let scale = transform.scale
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: transform.offset.x, y: transform.offset.y)
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        context.fill(area)
        context.interpolationQuality = ratio >= 1 ? .none : .high
        document.draw(in: context, preview: preview)
        context.setLineWidth(1 / backing / scale)
        context.setStrokeColor(NSColor.separatorColor.cgColor)
        context.stroke(area.insetBy(dx: -0.5 / backing / scale, dy: -0.5 / backing / scale))
        if let selection {
            context.setFillColor(CGColor(gray: 0, alpha: 0.45))
            context.addRect(document.crop)
            context.addRect(selection)
            context.fillPath(using: .evenOdd)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(1.5 / scale)
            context.stroke(selection)
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.6))
            context.setLineDash(phase: 0, lengths: [5 / scale, 5 / scale])
            context.stroke(selection)
        }
    }

    override func mouseDown(with event: NSEvent) {
        finishText()
        window?.makeFirstResponder(self)
        let start = transform.source(convert(event.locationInWindow, from: nil))
        guard document.crop.contains(start) else { return }
        switch tool {
        case .number:
            apply(.annotation(mark(.number(start, document.nextNumber))))
        case .text:
            beginText(at: start)
        default:
            points = [start]
            if tool == .pen {
                penBounds = CGRect(origin: start, size: .zero)
                preview = mark(.pen(points))
                setNeedsDisplay(previewBounds)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !points.isEmpty else { return }
        autoscroll(with: event)
        updateGesture(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard !points.isEmpty else { return }
        updateGesture(event)
        commitEdits()
    }

    func commitEdits() {
        finishText()
        guard !points.isEmpty else { return }
        if let selection { apply(.crop(selection)) }
        else if let preview { apply(.annotation(preview)) }
        cancelGesture()
    }

    private func mark(_ shape: EditorAnnotation.Shape) -> EditorAnnotation {
        EditorAnnotation(shape: shape, ink: ink, width: lineWidth)
    }

    private func cancelGesture() {
        points.removeAll()
        penBounds = .null
        preview = nil
        selection = nil
        needsDisplay = true
        onChange?()
    }

    private func updateGesture(_ event: NSEvent) {
        guard let start = points.first else { return }
        let oldSelection = selection
        let oldBounds = previewBounds
        let oldMosaic = tool == .mosaic ? preview : nil
        defer {
            if selection != oldSelection {
                // Entering or leaving crop mode changes the shaded area.
                needsDisplay = true
                onChange?()
            } else {
                let dirty = oldBounds.union(previewBounds)
                if !dirty.isNull { setNeedsDisplay(dirty) }
            }
        }
        preview = nil
        selection = nil
        let bounds = document.crop
        let raw = transform.source(convert(event.locationInWindow, from: nil))
        var end = CGPoint(x: min(max(raw.x, bounds.minX), bounds.maxX),
                          y: min(max(raw.y, bounds.minY), bounds.maxY))
        let dx = end.x - start.x, dy = end.y - start.y
        let distance = hypot(dx, dy)
        if tool == .pen {
            if points.last != end {
                points.append(end)
                penBounds = penBounds.union(CGRect(origin: end, size: .zero))
            }
            preview = mark(.pen(points))
            return
        }
        guard distance * transform.scale > 2 else { return }
        if event.modifierFlags.contains(.shift) {
            if tool == .arrow {
                let step = CGFloat.pi / 4
                let angle = (atan2(dy, dx) / step).rounded() * step
                let ux = cos(angle), uy = sin(angle)
                let horizontalLimit = ux > 0 ? bounds.maxX - start.x : start.x - bounds.minX
                let verticalLimit = uy > 0 ? bounds.maxY - start.y : start.y - bounds.minY
                let length = min(distance, horizontalLimit / max(abs(ux), 0.0001), verticalLimit / max(abs(uy), 0.0001))
                end = CGPoint(x: min(bounds.maxX, max(bounds.minX, start.x + length * ux)),
                              y: min(bounds.maxY, max(bounds.minY, start.y + length * uy)))
            } else {
                let side = min(abs(dx), abs(dy))
                end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            }
        }
        if tool == .arrow { preview = mark(.arrow(start, end)); return }
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        guard !rect.isEmpty else { return }
        switch tool {
        case .rectangle: preview = mark(.rectangle(rect))
        case .highlight: preview = mark(.highlight(rect))
        case .cover: preview = mark(.cover(rect))
        case .mosaic:
            if let oldMosaic, oldMosaic.width == lineWidth,
               case .mosaic(let region) = oldMosaic.shape, region == rect.integral {
                preview = oldMosaic
            } else {
                preview = EditorAnnotation.pixelated(rect, source: document.image, width: lineWidth)
            }
        case .crop:
            if min(rect.width, rect.height) * transform.scale > 2 { selection = rect.integral }
        default: break
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            if !points.isEmpty { cancelGesture() } else { window?.performClose(nil) }
        } else if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  let selected = EditorTool.allCases.first(where: { $0.key == event.charactersIgnoringModifiers?.lowercased() }) {
            selectTool(selected)
        } else { super.keyDown(with: event) }
    }

    private func beginText(at point: CGPoint) {
        let field = NSTextField()
        field.placeholderString = textPrompt
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.maximumNumberOfLines = 1
        field.cell?.isScrollable = true
        field.delegate = self
        anchor = point
        input = field
        addSubview(field)
        positionInput()
        window?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.allowsUndo = true
    }

    private func positionInput() {
        guard let input else { return }
        input.font = .systemFont(ofSize: min(max(lineWidth * 7 * transform.scale, 14), 30), weight: .semibold)
        let point = transform.canvas(anchor)
        let bounds = visibleRect.insetBy(dx: 5, dy: 5)
        let width = min(bounds.width, max(235, input.fittingSize.width + 46))
        let height = input.fittingSize.height
        input.frame = CGRect(x: max(bounds.minX, min(point.x - 5, bounds.maxX - width)),
                             y: max(bounds.minY, min(point.y - height + 5, bounds.maxY - height)),
                             width: width, height: height)
    }

    func controlTextDidChange(_ obj: Notification) { positionInput(); onChange?() }
    func controlTextDidEndEditing(_ obj: Notification) { finishText() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if textView.hasMarkedText() { return false }
            if !pendingText.isEmpty {
                window?.performClose(nil)
                return true
            }
            finishText(cancel: true)
        } else if selector == #selector(NSResponder.insertNewline(_:)) {
            finishText()
        } else { return false }
        window?.makeFirstResponder(self)
        return true
    }

    func finishText(cancel: Bool = false) {
        guard let field = input else { return }
        let value = pendingText
        input = nil
        field.delegate = nil
        field.removeFromSuperview()
        if !cancel, !value.isEmpty { apply(.annotation(mark(.text(anchor, value)))) }
        else { onChange?() }
    }
}
