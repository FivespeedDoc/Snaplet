import AppKit
// Draw in a 1024 point coordinate system. Round line ends stay aligned at small sizes.
let dir = URL(fileURLWithPath:".build/Snaplet.iconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for side in [16,32,128,256,512] {
    for multiplier in 1...2 {
        let n = side * multiplier
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)!
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
        let tile = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:194,yRadius:194)
        context.saveGState()
        context.setShadow(offset: CGSize(width:0,height:-12), blur:23, color:NSColor.black.withAlphaComponent(0.3).cgColor)
        NSColor.black.setFill()
        tile.fill()
        context.restoreGState()
        NSGradient(colors:[NSColor(srgbRed:0.06,green:0.21,blue:0.28,alpha:1),NSColor(srgbRed:0.03,green:0.53,blue:0.53,alpha:1),NSColor(srgbRed:0.22,green:0.86,blue:0.72,alpha:1)])!.draw(in:tile, angle:55)
        NSColor.white.withAlphaComponent(0.4).setStroke()
        tile.lineWidth=5; tile.stroke()
        context.translateBy(x:512,y:512)
        context.setShadow(offset:.init(width:0,height:-8),blur:12,color:NSColor.black.withAlphaComponent(0.16).cgColor)
        for _ in 0..<4 {
            let p=NSBezierPath()
            p.move(to:.init(x:-241,y:118)); p.line(to:.init(x:-241,y:170))
            p.curve(to:.init(x:-170,y:241),controlPoint1:.init(x:-241,y:215),controlPoint2:.init(x:-215,y:241))
            p.line(to:.init(x:-118,y:241))
            p.lineWidth=62; p.lineCapStyle = .round
            NSColor.white.setStroke(); p.stroke()
            context.rotate(by: .pi/2)
        }
        let spark=NSBezierPath()
        spark.move(to:.init(x:0,y:169))
        spark.curve(to:.init(x:169,y:0),controlPoint1:.init(x:24,y:58),controlPoint2:.init(x:53,y:22))
        spark.curve(to:.init(x:0,y:-169),controlPoint1:.init(x:53,y:-22),controlPoint2:.init(x:24,y:-58))
        spark.curve(to:.init(x:-169,y:0),controlPoint1:.init(x:-24,y:-58),controlPoint2:.init(x:-53,y:-22))
        spark.curve(to:.init(x:0,y:169),controlPoint1:.init(x:-53,y:22),controlPoint2:.init(x:-24,y:58))
        NSColor(srgbRed:0.88,green:1,blue:0.78,alpha:1).setFill(); spark.fill()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(side)x\(side)"+(multiplier==2 ? "@2x" : "")+".png"
        try rep.representation(using:.png, properties:[:])!.write(to: dir.appendingPathComponent(name))
    }
}
// Bundle the PNG representations without requiring an icon services daemon.
func length(_ n: Int) -> Data {
    var size = UInt32(n).bigEndian
    return withUnsafeBytes(of: &size) { Data($0) }
}
var payload = Data()
for (key, file) in [("icp4","16x16"), ("ic11","16x16@2x"), ("icp5","32x32"), ("ic12","32x32@2x"),
                    ("ic07","128x128"), ("ic13","128x128@2x"), ("ic08","256x256"), ("ic14","256x256@2x"),
                    ("ic09","512x512"), ("ic10","512x512@2x")] {
    let png = try Data(contentsOf:dir.appendingPathComponent("icon_"+file+".png"))
    payload.append(Data(key.utf8) + length(png.count+8) + png)
}
try (Data("icns".utf8) + length(payload.count+8) + payload).write(to: URL(fileURLWithPath:".build/Snaplet.icns"))
