import AppKit

/// Each panel joins the current Space without activating Snaplet. Returning
/// key focus to the source application is then handled by AppKit on orderOut.
@MainActor
final class CapturePanel: NSPanel {
    let canvas: CaptureCanvas

    init(screen: NSScreen, image: CGImage) {
        canvas = CaptureCanvas(screen: screen, image: image)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
        hasShadow = false
        backgroundColor = .black
        sharingType = .none
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)
        let background = NSImageView(frame: canvas.bounds)
        background.wantsLayer = true
        background.imageScaling = .scaleAxesIndependently
        background.image = NSImage(cgImage: image, size: canvas.bounds.size)
        background.addSubview(canvas)
        contentView = background
        initialFirstResponder = canvas
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { canvas.onCancel?() }
}

struct CaptureMark: Equatable {
    var windowMode = false
    var selection: CGRect?
    var pointer: CGPoint?
    var label: String?
    var hint: String?
}

/// Lay out keyboard shortcuts only when the hint changes. A narrow display
/// can wrap the full instruction instead of dropping the last shortcuts.
struct CaptureHint {
    let text: NSAttributedString
    let badge: CGRect
    let textFrame: CGRect
    static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    init(_ value: String, in bounds: CGRect, top: Bool) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        text = NSAttributedString(string: value, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white, .paragraphStyle: style
        ])
        let width = max(1, min(bounds.width - 48, ceil(text.size().width) + 2))
        let layout = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                       options: Self.options)
        let height = ceil(layout.height)
        let badgeHeight = max(34, height + 14)
        let y = top ? bounds.maxY - 46 - badgeHeight : bounds.minY + 38
        badge = CGRect(x: round(bounds.midX - width / 2) - 16, y: y, width: width + 32, height: badgeHeight)
        textFrame = CGRect(x: badge.minX + 16, y: round(badge.midY - height / 2), width: width, height: height)
    }
}

@MainActor
final class CaptureCanvas: NSView {
    let display: NSScreen
    let image: CGImage
    let grid: CaptureGeometry
    lazy var sampler = CaptureRaster.Sampler()
    var onEvent: ((NSEvent, CaptureCanvas) -> Void)?
    var onCancel: (() -> Void)?

    private let mint = NSColor(srgbRed: 0.35, green: 0.96, blue: 0.80, alpha: 1)
    private let ink = NSColor(srgbRed: 0.065, green: 0.083, blue: 0.10, alpha: 0.94)
    private var cursor: NSCursor { mark.windowMode ? .pointingHand : .crosshair }
    private var tracking: NSTrackingArea?
    private var hairline: CGFloat { 1 / display.backingScaleFactor }
    private var hint: CaptureHint?

    var mark = CaptureMark() {
        didSet {
            guard mark != oldValue else { return }
            if mark.hint != oldValue.hint || hintAtTop(mark) != hintAtTop(oldValue) {
                if let hint { setNeedsDisplay(hint.badge.insetBy(dx: -14, dy: -16)) }
                hint = mark.hint.map { CaptureHint($0, in: bounds, top: hintAtTop(mark)) }
                if let hint { setNeedsDisplay(hint.badge.insetBy(dx: -14, dy: -16)) }
            }
            if mark.windowMode != oldValue.windowMode {
                window?.invalidateCursorRects(for: self)
                needsDisplay = true
                return
            }
            if mark.selection != oldValue.selection {
                if !mark.windowMode, let old = oldValue.selection, let new = mark.selection {
                    for rect in CaptureGeometry.dragDamage(from: old, to: new) { setNeedsDisplay(rect) }
                } else {
                    for case let rect? in [oldValue.selection, mark.selection] {
                        setNeedsDisplay(rect.insetBy(dx: -3, dy: -3))
                    }
                }
            }
            for case let point? in [oldValue.pointer, mark.pointer] {
                setNeedsDisplay(tooltip(at: point).insetBy(dx: -14, dy: -16))
            }
        }
    }

    init(screen: NSScreen, image: CGImage) {
        display = screen
        self.image = image
        grid = CaptureGeometry(points: screen.frame.size, pixels: CGSize(width: image.width, height: image.height))
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                         .mouseEnteredAndExited, .cursorUpdate],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { onEvent?(event, self) }
    override func mouseMoved(with event: NSEvent) { onEvent?(event, self) }
    override func mouseDown(with event: NSEvent) { onEvent?(event, self) }
    override func mouseDragged(with event: NSEvent) { onEvent?(event, self) }
    override func mouseUp(with event: NSEvent) { onEvent?(event, self) }
    override func rightMouseDown(with event: NSEvent) { onEvent?(event, self) }
    override func keyDown(with event: NSEvent) { onEvent?(event, self) }
    override func flagsChanged(with event: NSEvent) { onEvent?(event, self) }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    override func draw(_ dirtyRect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let mask = NSBezierPath(rect: bounds)
        mask.windingRule = .evenOdd
        if let rect = mark.selection { mask.append(selectionPath(rect)) }
        NSColor.black.withAlphaComponent(0.34).setFill()
        mask.fill()
        if let rect = mark.selection { outline(rect) }
        if let hint, needsToDraw(hint.badge.insetBy(dx: -14, dy: -16)) {
            bubble(hint.badge, radius: 17, context: context)
            hint.text.draw(with: hint.textFrame, options: CaptureHint.options)
        }
        guard let pointer = mark.pointer else { return }
        let rect = tooltip(at: pointer)
        guard needsToDraw(rect.insetBy(dx: -14, dy: -16)) else { return }
        if mark.windowMode {
            if let label = mark.label, !label.isEmpty {
                bubble(rect, radius: 9, context: context)
                centered(styled(label, font: .systemFont(ofSize: 12, weight: .medium)), in: rect)
            }
        } else {
            lens(at: grid.sample(at: pointer), in: rect, context: context)
        }
    }

    private func selectionPath(_ rect: CGRect) -> NSBezierPath {
        mark.windowMode ? NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10) : NSBezierPath(rect: rect)
    }

    private func outline(_ rect: CGRect) {
        let line = selectionPath(rect)
        if mark.windowMode {
            mint.withAlphaComponent(0.12).setFill()
            line.fill()
        }
        NSColor.black.withAlphaComponent(0.36).setStroke()
        line.lineWidth = mark.windowMode ? 4 : 2.5
        line.stroke()
        (mark.windowMode ? mint : NSColor.white).setStroke()
        line.lineWidth = mark.windowMode ? 2 : 1
        line.stroke()
        guard !mark.windowMode else { return }
        let length = min(12, rect.width / 3, rect.height / 3)
        let corners = NSBezierPath()
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                corners.move(to: CGPoint(x: x + (x == rect.minX ? length : -length), y: y))
                corners.line(to: CGPoint(x: x, y: y))
                corners.line(to: CGPoint(x: x, y: y + (y == rect.minY ? length : -length)))
            }
        }
        corners.lineWidth = 2.5
        corners.lineCapStyle = .round
        corners.lineJoinStyle = .round
        mint.setStroke()
        corners.stroke()
    }

    private func hintAtTop(_ state: CaptureMark) -> Bool {
        state.hint != nil && (state.pointer?.y ?? bounds.height) < 90
    }

    private func tooltip(at point: CGPoint) -> CGRect {
        let size = mark.windowMode ? CGSize(width: 164, height: 30) : CGSize(width: 114, height: 119)
        let dx = point.x + size.width + 22 < bounds.width ? 18 : -size.width - 18
        let dy = point.y > size.height + 24 ? -size.height - 18 : 18
        let x = min(max(round(point.x + dx), 6), bounds.width - size.width - 6)
        let y = min(max(round(point.y + dy), 6), bounds.height - size.height - 6)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    private func bubble(_ rect: CGRect, radius: CGFloat, context: CGContext) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 8,
                          color: NSColor.black.withAlphaComponent(0.28).cgColor)
        ink.setFill()
        path.fill()
        context.restoreGState()
        path.lineWidth = hairline
        NSColor.white.withAlphaComponent(0.27).setStroke()
        path.stroke()
    }

    private func styled(_ value: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: NSColor.white])
    }

    private func centered(_ text: NSAttributedString, in rect: CGRect) {
        let size = text.size()
        let width = min(ceil(size.width), rect.width - 12)
        let frame = CGRect(x: round(rect.midX - width * 0.5), y: round(rect.midY - size.height * 0.5),
                           width: width, height: ceil(size.height))
        text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func lens(at pixel: CGPoint, in rect: CGRect, context: CGContext) {
        bubble(rect, radius: 11, context: context)
        let cell: CGFloat = 8
        let field = CGRect(x: rect.minX + 5, y: rect.maxY - 93, width: 13 * cell, height: 11 * cell)
        let target = CGRect(x: pixel.x - 6, y: pixel.y - 5, width: 13, height: 11)
        let available = target.intersection(CGRect(origin: .zero, size: grid.pixels))
        let drawn = CGRect(x: field.minX + (available.minX - target.minX) * cell,
                           y: field.minY + (target.maxY - available.maxY) * cell,
                           width: available.width * cell, height: available.height * cell)
        context.saveGState()
        NSBezierPath(roundedRect: field, xRadius: 6, yRadius: 6).addClip()
        context.interpolationQuality = .none
        context.setShouldAntialias(false)
        if let pixels = image.cropping(to: available) { context.draw(pixels, in: drawn) }
        context.setFillColor(NSColor.black.withAlphaComponent(0.19).cgColor)
        for i in 1..<13 {
            context.fill(CGRect(x: field.minX + CGFloat(i) * cell, y: field.minY, width: hairline, height: field.height))
        }
        for i in 1..<11 {
            context.fill(CGRect(x: field.minX, y: field.minY + CGFloat(i) * cell, width: field.width, height: hairline))
        }
        let center = CGRect(x: field.midX - cell / 2, y: field.midY - cell / 2, width: cell, height: cell)
        context.setStrokeColor(NSColor.black.cgColor)
        context.stroke(center.insetBy(dx: -1, dy: -1), width: 3)
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(center.insetBy(dx: -0.5, dy: -0.5), width: 1)
        context.restoreGState()
        let value = mark.label ?? sampler.hex(in: image, at: pixel) ?? "—"
        let text = styled(value, font: .monospacedSystemFont(ofSize: 12, weight: .medium))
        centered(text, in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 25))
    }
}
