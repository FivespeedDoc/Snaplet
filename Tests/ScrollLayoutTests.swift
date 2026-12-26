import AppKit

enum ScrollLayoutTests {
    @MainActor static func run() {
        checkOutline()
        let screen = CGRect(x: -1280, y: -240, width: 1280, height: 960)
        let visible = CGRect(x: -1280, y: -180, width: 1280, height: 870)
        let size = CGSize(width: 200, height: 120)
        let local = CGRect(x: 380.5, y: 200, width: 480, height: 400)
        let center = ScrollLayout.selection(local, screen: screen)
        precondition(center == CGRect(x: -899.5, y: 120, width: 480, height: 400))
        let clipped = ScrollLayout.selection(CGRect(x: -30, y: 800, width: 350, height: 210), screen: screen)
        precondition(clipped == CGRect(x: -1280, y: -240, width: 320, height: 160))
        precondition(ScrollLayout.selection(CGRect(origin: .zero, size: screen.size), screen: screen) == screen)
        precondition(ScrollLayout.selection(local.offsetBy(dx: 1280, dy: 0), screen: screen).isNull)

        func place(_ rect: CGRect, horizontal: Bool) -> CGRect {
            let result = ScrollLayout.place(selection: rect, visible: visible, size: size, horizontal: horizontal)
            precondition(visible.contains(result) && result.size == size)
            return result
        }
        let right = place(center, horizontal: false)
        let below = place(center, horizontal: true)
        precondition(right.minX > center.maxX && right.midY == center.midY)
        precondition(below.maxY < center.minY && below.midX == center.midX)
        let atRight = center.offsetBy(dx: 400, dy: 0)
        precondition(place(atRight, horizontal: false).maxX < atRight.minX)
        precondition(place(clipped, horizontal: true).minY > clipped.maxY)

        // Tight sides can still fit by reducing the gap, or by switching axes.
        let tight = CGRect(x: visible.minX, y: 0, width: visible.width - size.width - 2, height: 500)
        precondition(place(tight, horizontal: false).minX >= tight.maxX)
        let wide = CGRect(x: visible.minX, y: 0, width: visible.width, height: 500)
        precondition(place(wide, horizontal: false).maxY < wide.minY)
        let tall = CGRect(x: -900, y: visible.minY, width: 400, height: visible.height)
        precondition(place(tall, horizontal: true).minX > tall.maxX)

        let almostFull = CGRect(x: -1180, y: -100, width: 1130, height: 770)
        for horizontal in [false, true] {
            let corner = place(almostFull, horizontal: horizontal)
            precondition(corner.origin == visible.origin)
            precondition(corner.intersection(almostFull).size == CGSize(width: 100, height: 40))
            let full = place(screen, horizontal: horizontal)
            precondition(full.maxX == visible.maxX)
            precondition(horizontal ? full.minY == visible.minY : full.maxY == visible.maxY)
        }
        let tiny = CGRect(x: -100, y: -40, width: 80, height: 40)
        precondition(ScrollLayout.place(selection: screen, visible: tiny, size: size, horizontal: false) == tiny)
    }

    @MainActor private static func checkOutline() {
        let screen = CGRect(x:-800,y:640,width:180,height:120)
        let selected = screen.insetBy(dx:36,dy:30)
        let view = ScrollOutlineView(screen:screen,selection:selected)
        precondition(view.hitTest(CGPoint(x:90,y:60)) == nil)
        let bitmap = Images.bitmap(180,120)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:bitmap,flipped:false)
        func sample(_ x:Int) -> SIMD4<UInt8> {
            let row = bitmap.data!.advanced(by:60 * bitmap.bytesPerRow)
            return row.assumingMemoryBound(to:SIMD4<UInt8>.self)[x]
        }
        view.draw(view.bounds)
        precondition(sample(90).w == 0 && sample(15).w > 0 && sample(15).w < 90)
        let live = sample(34)
        precondition(live.w > 200 && live.y > live.x)
        view.warning = true
        view.draw(view.bounds)
        let paused = sample(34)
        precondition(paused.w > 200 && paused.x > paused.z && sample(90).w == 0)
    }
}
