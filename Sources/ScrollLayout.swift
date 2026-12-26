import CoreGraphics

enum ScrollLayout {
    /// Convert ScreenCaptureKit's display-local, top-left points to global AppKit points.
    static func selection(_ rect: CGRect, screen: CGRect) -> CGRect {
        CGRect(x: screen.minX + rect.minX, y: screen.maxY - rect.maxY,
               width: rect.width, height: rect.height).intersection(screen)
    }

    static func place(selection: CGRect, visible: CGRect, size: CGSize, horizontal: Bool) -> CGRect {
        guard !visible.isEmpty else { return .null }
        let width = min(size.width, visible.width), height = min(size.height, visible.height)
        let maxX = visible.maxX - width, maxY = visible.maxY - height
        let gap: CGFloat = 12
        func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            CGRect(x: min(maxX, max(visible.minX, x)), y: min(maxY, max(visible.minY, y)),
                   width: width, height: height)
        }

        guard !selection.isEmpty else { return frame(maxX, maxY) }
        let x = selection.midX - width / 2, y = selection.midY - height / 2
        let right = frame(selection.maxX + gap, y)
        let left = frame(selection.minX - width - gap, y)
        let below = frame(x, selection.minY - height - gap)
        let above = frame(x, selection.maxY + gap)
        let sides = horizontal ? [below, above, right, left] : [right, left, below, above]
        if let outside = sides.first(where: { $0.intersection(selection).isEmpty }) {
            return outside
        }

        // Overlap is the product of two lengths. Minimize each independently by
        // using the edge with the larger free margin, breaking ties by scroll axis.
        let covered = selection.intersection(visible)
        let leftSpace = covered.minX - visible.minX, rightSpace = visible.maxX - covered.maxX
        let bottomSpace = covered.minY - visible.minY, topSpace = visible.maxY - covered.maxY
        let bottom = bottomSpace > topSpace || (bottomSpace == topSpace && horizontal)
        return frame(leftSpace > rightSpace ? visible.minX : maxX, bottom ? visible.minY : maxY)
    }
}
