import AppKit
import CoreText

// Reproducible capture pipeline measurements. No screen, clipboard, or user files.
@main enum Benchmark {
    static func syntheticPage(_ w:Int, _ h:Int) -> CGImage {
        let ctx = Images.bitmap(w,h)!
        ctx.setFillColor(CGColor(gray:0.97,alpha:1))
        ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        let font = CTFontCreateWithName("Menlo" as CFString, 19, nil)
        for row in 0..<(h / 42) {
            if row % 2 == 1 {
                ctx.setFillColor(CGColor(srgbRed:0.9,green:0.95,blue:0.94,alpha:1))
                ctx.fill(CGRect(x:0,y:row*42,width:w,height:42))
            }
            let snippet = "Line \(row)  |  Screenshot example · 2026    The quick brown fox jumps over the lazy dog.  0123456789    "
            let attr = NSAttributedString(string:String(repeating:snippet,count:w/820+1),
                                          attributes:[NSAttributedString.Key(kCTFontAttributeName as String):font])
            ctx.textPosition = CGPoint(x:10,y:row*42+14)
            CTLineDraw(CTLineCreateWithAttributedString(attr),ctx)
        }
        return ctx.makeImage()!
    }
    static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func report(_ label:String, _ samples:[Double]) {
        let sorted = samples.sorted()
        print("\(label)  median \(String(format:"%.2f",sorted[sorted.count/2])) ms  n=\(sorted.count)")
    }
    @MainActor static func main() async throws {
        let suite = "Snaplet-bench-\(UUID().uuidString)"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let prefs = UserDefaults(suiteName:suite)!
        prefs.set(1,forKey:"historyDays")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {
            prefs.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:dir)
        }
        for (w,h) in [(1920,1080),(3840,2160)] {
            let image = syntheticPage(w,h)
            var png = try Images.data(image)
            var encode = [Double](), thumbs = [Double]()
            for _ in 0..<9 {
                try autoreleasepool {
                    let start = now()
                    png = try Images.data(image)
                    let encoded = now()
                    let thumb = Images.thumbnail(image)
                    let finished = now()
                    precondition(thumb.width == 400 && Images.read(png)?.width == w)
                    encode.append(encoded - start)
                    thumbs.append(finished - encoded)
                }
            }
            report("\(w)x\(h) PNG [\(png.count) B]",encode)
            report("\(w)x\(h) thumbnail",thumbs)
            if w == 1920 {
                for _ in 0..<20 { try png.write(to:dir.appendingPathComponent(UUID().uuidString+".png")) }
            }
        }
        var timings = [Double](), prunes = [Double]()
        for round in 0...5 {
            let store = History(directory:dir,defaults:prefs)
            let t = now()
            #if BASELINE
            try store.load()
            #else
            try await store.load()
            #endif
            let elapsed = now() - t
            if round == 0 { report("Initial restore (20 uncached PNGs)",[elapsed]) }
            else { timings.append(elapsed) }
            precondition(store.items.count == 20)
            let start = now()
            for _ in 0..<1000 { try store.prune() }
            if round > 0 { prunes.append(now()-start) }
        }
        report("Reopen 20 PNGs",timings)
        report("History policy check x1000",prunes)
    }
}
