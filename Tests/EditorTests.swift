import AppKit

@MainActor
enum EditorTests {
    private static func fixture() -> CGImage {
        let context = EditorDocument.bitmap(width: 160, height: 120)!
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 80, width: 160, height: 40))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 40))
        context.clear(CGRect(x: 145, y: 0, width: 15, height: 15))
        return context.makeImage()!
    }

    // The y arguments in test cases are bottom-up image coordinates.
    private static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let area = CGRect(x: x, y: image.height - 1 - y, width: 1, height: 1)
        let cell = image.cropping(to: area)!
        let context = EditorDocument.bitmap(width: 1, height: 1)!
        context.draw(cell, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return withExtendedLifetime(context) {
            Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: 4))
        }
    }

    private static func edit(_ shape: EditorAnnotation.Shape) -> EditorDocument.Change {
        .annotation(EditorAnnotation(shape: shape, ink: .black, width: 3))
    }

    private static func verifyClosing(_ image: CGImage) {
        var doc = EditorDocument(image: image)
        precondition(!doc.hasUnsavedChanges)
        doc.apply(edit(.pen([CGPoint(x: 7, y: 12)])))
        precondition(doc.hasUnsavedChanges)
        doc.undo()
        precondition(!doc.hasUnsavedChanges)
        doc.redo()
        doc.markSaved()
        doc.undo()
        precondition(doc.hasUnsavedChanges)
        doc.redo()
        precondition(!doc.hasUnsavedChanges)
        doc.undo()
        doc.apply(edit(.cover(CGRect(x: 3, y: 4, width: 2, height: 5))))
        precondition(doc.hasUnsavedChanges && !doc.canRedo)
        doc.markSaved()
        doc.apply(.frame(EditorFrame(background: .mint)))
        precondition(doc.hasUnsavedChanges)
        doc.undo()
        precondition(!doc.hasUnsavedChanges)

        precondition(EditorCloseDecision.mayClose(changed: false, ask: { fatalError() }, save: { fatalError() }))
        precondition(!EditorCloseDecision.mayClose(changed: true, ask: { .cancel }, save: { fatalError() }))
        precondition(EditorCloseDecision.mayClose(changed: true, ask: { .discard }, save: { fatalError() }))
        precondition(!EditorCloseDecision.mayClose(changed: true, ask: { .saveProject }, save: { false }))
        precondition(EditorCloseDecision.mayClose(changed: true, ask: { .saveProject }, save: { true }))
    }

    // Repaint only the dirty region at each drag sample and compare it with a
    // fresh canvas. Include a permanent mask where previews cross each other.
    private static func verifyPreviewUpdates(_ image: CGImage) {
        var document = EditorDocument(image: image)
        document.apply(edit(.cover(CGRect(x: 24.5, y: 27.6, width: 45, height: 48))))
        let a = CGPoint(x: 35, y: 40), b = CGPoint(x: 132, y: 108), c = CGPoint(x: 22, y: 90)
        let r = CGRect(x: 6.3, y: 20.2, width: 124.4, height: 85.7)
        let s = CGRect(x: 33.6, y: 10.7, width: 39.6, height: 54.9)
        func mark(_ shape: EditorAnnotation.Shape) -> EditorAnnotation {
            EditorAnnotation(shape: shape, ink: .black, width: 4)
        }
        let drags: [[EditorAnnotation]] = [
            [mark(.pen([a])), mark(.pen([a, b])), mark(.pen([a, b, c])), mark(.pen([a, b, c, .zero]))],
            [mark(.arrow(a, b)), mark(.arrow(a, c)), mark(.arrow(a, .zero))],
            [mark(.rectangle(r)), mark(.rectangle(s))],
            [mark(.highlight(r)), mark(.highlight(s))],
            [mark(.cover(r)), mark(.cover(s))],
            [EditorAnnotation.pixelated(r, source: image, width: 4)!,
             EditorAnnotation.pixelated(s, source: image, width: 4)!]
        ]
        for ratio: CGFloat in [0.75, 1, 2] {
            let transform = EditorTransform(output: document.outputRect, viewport: CGSize(width: 390, height: 300),
                                            zoom: .actual(ratio), backing: 1)
            let area = CGRect(origin: .zero, size: transform.size)
            func draw(_ context: CGContext, _ preview: EditorAnnotation?, _ dirty: CGRect) {
                context.saveGState()
                context.clip(to: dirty)
                context.clear(area)
                context.translateBy(x: transform.offset.x, y: transform.offset.y)
                context.scaleBy(x: transform.scale, y: transform.scale)
                context.interpolationQuality = ratio >= 1 ? .none : .high
                document.draw(in: context, preview: preview)
                context.restoreGState()
            }
            let partial = EditorDocument.bitmap(width: Int(area.width), height: Int(area.height))!
            let full = EditorDocument.bitmap(width: Int(area.width), height: Int(area.height))!
            for drag in drags {
                draw(partial, nil, area)
                var previous: CGRect = .null
                var stroke: CGRect = .null
                for preview in drag {
                    if case .pen(let path) = preview.shape, let end = path.last {
                        stroke = stroke.union(CGRect(origin: end, size: .zero))
                    }
                    let current = transform.previewBounds(preview, penBounds: stroke)
                    let dirty = previous.union(current)
                    draw(partial, preview, dirty)
                    draw(full, preview, area)
                    let p = partial.data!, f = full.data!
                    for row in 0..<full.height {
                        precondition(memcmp(p + row * partial.bytesPerRow, f + row * full.bytesPerRow, full.width * 4) == 0)
                    }
                    previous = current
                }
            }
        }
    }

    static func run() throws {
        let image = fixture()
        verifyClosing(image)
        verifyPreviewUpdates(image)
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        let black: [UInt8] = [0, 0, 0, 255]
        let white: [UInt8] = [255, 255, 255, 255]
        var document = EditorDocument(image: image)
        precondition(!document.canUndo && !document.canRedo)
        precondition(document.renderedImage() === image)

        document.apply(edit(.cover(CGRect(x: 5.5, y: 4.1, width: 20.4, height: 14.4))))
        document.apply(edit(.cover(CGRect(x: 149, y: 2, width: 4, height: 4))))
        let masked = document.renderedImage()!
        let solid = pixel(masked, 5, 4)
        precondition(solid[0] < 48 && solid[0] == solid[1] && solid[1] == solid[2] && solid[3] == 255)
        precondition(pixel(masked, 25, 18) == solid && pixel(masked, 149, 2) == solid)
        precondition(pixel(masked, 4, 4) == blue && pixel(masked, 26, 18) == blue)
        precondition(pixel(masked, 5, 115) == red && pixel(masked, 154, 2)[3] == 0)
        let mosaic = EditorAnnotation.pixelated(CGRect(x: 0, y: 0, width: 45, height: 32), source: image, width: 3)!
        document.apply(.annotation(mosaic))
        document.apply(edit(.highlight(CGRect(x: 0, y: 0, width: 16, height: 12))))
        let overlaid = document.renderedImage()!
        precondition(pixel(overlaid, 6, 7) == solid && pixel(overlaid, 42, 30) == blue)
        precondition(pixel(overlaid, 1, 1)[2] < 200)
        precondition(EditorAnnotation.pixelated(.zero, source: image, width: 2) == nil)

        document = EditorDocument(image: image)
        document.apply(edit(.arrow(CGPoint(x: 20, y: 10), CGPoint(x: 100, y: 10))))
        document.apply(edit(.rectangle(CGRect(x: 45, y: 30, width: 35, height: 35))))
        document.apply(edit(.pen([CGPoint(x: 10, y: 45), CGPoint(x: 35, y: 45), CGPoint(x: 36, y: 67)])))
        document.apply(edit(.number(CGPoint(x: 126, y: 60), document.nextNumber)))
        document.apply(edit(.text(CGPoint(x: 8, y: 117), "标注 A")))
        let drawn = document.renderedImage()!
        precondition(drawn.width == 160 && drawn.height == 120)
        precondition(pixel(drawn, 60, 10) == black && pixel(drawn, 20, 45) == black)
        precondition(pixel(drawn, 45, 54) == black && pixel(drawn, 55, 54) == white)
        precondition(pixel(drawn, 119, 60) == black && document.nextNumber == 2)
        precondition((94...115).contains { y in (9...30).contains { x in pixel(drawn, x, y)[0] < 100 } })
        document.undo()
        document.undo()
        precondition(document.nextNumber == 1 && document.canRedo)
        document.redo()
        precondition(document.nextNumber == 2)
        document.apply(.crop(CGRect(x: 20, y: 5, width: 80, height: 100)))
        precondition(!document.canRedo)
        let crop = document.renderedImage()!
        precondition(crop.width == 80 && crop.height == 100)
        precondition(pixel(crop, 40, 5) == black && pixel(crop, 25, 49) == black)
        precondition(pixel(crop, 70, 56) == white) // A clipped number must not move into the crop.
        document.apply(.crop(CGRect(x: 90, y: 80, width: 150, height: 100)))
        precondition(document.crop == CGRect(x: 90, y: 80, width: 10, height: 25))
        let nested = document.renderedImage()!
        precondition(pixel(nested, 0, 0) == red)
        document.undo()
        document.apply(.frame(EditorFrame(background: .mint, padding: 0.1, radius: 0.06)))
        let framed = document.renderedImage()!
        precondition(framed.width == 96 && framed.height == 116)
        precondition(pixel(framed, 48, 13) == black && pixel(framed, 0, 0)[3] == 255)
        precondition(pixel(framed, 8, 8) != blue && pixel(framed, 0, 0) != pixel(framed, 0, 115))
        document.undo()
        precondition(document.outputRect == document.crop && document.frame.background == .none)
        document.redo()
        precondition(document.frame.background == .mint)

        let viewport = CGSize(width: 720, height: 480)
        for mode: EditorZoom in [.fit, .fitWidth, .fitHeight, .actual(1), .actual(4)] {
            for backing: CGFloat in [1, 2] {
                let transform = EditorTransform(output: document.outputRect, viewport: viewport, zoom: mode, backing: backing)
                let original = CGPoint(x: 40.21, y: 85.75)
                let roundTrip = transform.source(transform.canvas(original))
                precondition(hypot(original.x - roundTrip.x, original.y - roundTrip.y) < 0.0001)
                if mode == .actual(1) { precondition(transform.scale * backing == 1) }
            }
        }
        let long = CGRect(x: 0, y: 0, width: 1440, height: 18000)
        let transform = EditorTransform(output: long, viewport: viewport, zoom: .fitWidth, backing: 2)
        precondition(transform.size.height > viewport.height * 10 && transform.size.width == viewport.width)
        let wide = CGRect(x: 0, y: 0, width: 24000, height: 950)
        let panorama = EditorTransform(output: wide, viewport: viewport, zoom: .initial(wide.size), backing: 2)
        precondition(panorama.size.width > viewport.width * 10 && panorama.size.height == viewport.height)

        document.apply(edit(.cover(CGRect(x: 22, y: 15, width: 10, height: 10))))
        document.apply(.annotation(EditorAnnotation.pixelated(CGRect(x: 20, y: 5, width: 40, height: 25), source: image, width: 4)!))
        document.apply(edit(.text(CGPoint(x: 32, y: 92), "复原")))
        document.apply(edit(.highlight(CGRect(x: 35, y: 35, width: 10, height: 10))))
        let encoded = try EditorProject.encode(document)
        var restored = try EditorProject.decode(encoded)
        precondition(!restored.hasUnsavedChanges && restored.canUndo)
        precondition(restored.crop == document.crop && restored.frame == document.frame)
        precondition(restored.history.count == document.history.count && restored.nextNumber == document.nextNumber)
        let reopened = restored.renderedImage()!
        let original = document.renderedImage()!
        for point in [(0, 0), (11, 19), (29, 29), (38, 43), (56, 65), (75, 95)] {
            precondition(pixel(reopened, point.0, point.1) == pixel(original, point.0, point.1))
        }
        precondition(pixel(reopened, 11, 19) == solid)
        while restored.canUndo { restored.undo() }
        precondition(pixel(restored.renderedImage()!, 23, 16) == blue && restored.canRedo)
        precondition(restored.frame.background == .none && restored.nextNumber == 1)
        while restored.canRedo { restored.redo() }
        precondition(restored.outputRect == document.outputRect && restored.nextNumber == document.nextNumber)
        precondition(pixel(restored.renderedImage()!, 11, 19) == solid)

        precondition((try? EditorProject.decode(Data(encoded.dropLast()))) == nil)
        var damaged = encoded
        damaged[8] = 255
        precondition((try? EditorProject.decode(damaged)) == nil)
        damaged = encoded
        let png = encoded.range(of: Data([137, 80, 78, 71, 13, 10, 26, 10]))!.lowerBound
        damaged[png + 16] = 127
        precondition((try? EditorProject.decode(damaged)) == nil)
        var invalid = EditorDocument(image: image)
        invalid.apply(edit(.pen([CGPoint(x: -10, y: 50)])))
        precondition((try? EditorProject.encode(invalid)) == nil)
        invalid.undo()
        invalid.apply(edit(.text(.zero, String(repeating: "a", count: 8193))))
        precondition((try? EditorProject.encode(invalid)) == nil)
    }
}
