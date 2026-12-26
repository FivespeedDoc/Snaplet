import AppKit

// Deliberately separate from the app, with no capture or clipboard access.
@main @MainActor final class LatencyChecks:NSObject,NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let owner = LatencyChecks()
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }
    let label = NSTextField(wrappingLabelWithString:"")
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:370),
                          styleMask:[.titled,.closable],backing:.buffered,defer:false)
    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Snaplet · Latency"
        label.frame = NSRect(x:20,y:54,width:640,height:292)
        label.font = .monospacedSystemFont(ofSize:13,weight:.medium)
        let button = NSButton(title:"Close",target:self,action:#selector(quit))
        button.frame = NSRect(x:568,y:12,width:92,height:28)
        window.contentView!.addSubview(label)
        window.contentView!.addSubview(button)
        window.isReleasedWhenClosed = false
        window.center(); window.makeKeyAndOrderFront(nil)
        Task {
            do { try await measure() }
            catch { label.stringValue += "\nERROR " + error.localizedDescription }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    @objc func quit() { NSApp.terminate(nil) }

    private func sample(_ w:Int,_ h:Int, text:Bool, index:Int) -> CGImage {
        let ctx = Images.bitmap(w,h)!
        ctx.setFillColor(text ? .white : CGColor(srgbRed:0.74,green:0.89,blue:0.99,alpha:1))
        ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:ctx,flipped:false)
        let glyphs:NSString = text ? "中文文字识别 Local Capture \(index)" as NSString : "🐈     🐕"
        let attrs:[NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:text ? 52 : CGFloat(w)*0.257),.foregroundColor:NSColor.black]
        let size = glyphs.size(withAttributes:attrs)
        glyphs.draw(at:CGPoint(x:(CGFloat(w)-size.width)/2+CGFloat(index),y:(CGFloat(h)-size.height)/2),withAttributes:attrs)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }
    private func measure() async throws {
        #if BASELINE
        label.stringValue = "1.3.0 · Synthetic inputs · milliseconds"
        #else
        label.stringValue = "Updated · Synthetic inputs · milliseconds"
        #endif
        let clock = { ProcessInfo.processInfo.systemUptime }
        func printValues(_ name:String,_ times:[Double]) {
            let median = times.sorted()[times.count/2]
            label.stringValue += "\n" + name + String(format:"  %.1f   [",median) + times.map{String(format:"%.1f",$0)}.joined(separator:", ") + "]"
        }
        #if !BASELINE
        Task.detached(priority:.userInitiated) { await Recognition.prepare() }
        #endif
        try await Task.sleep(for:.milliseconds(600))
        var times = [Double]()
        for n in 0..<8 {
            let image = sample(960,600,text:true,index:n)
            let start = clock()
            let value = try await Recognition.text(in:image)
            let elapsed = (clock()-start)*1000
            guard value.lowercased().contains("capture"),value.replacingOccurrences(of:" ",with:"").contains("文字识别") else {
                throw SnapError("Unrecognized sample · " + value)
            }
            if n == 0 { printValues("Initial OCR after 600 ms selection",[elapsed]) }
            else { times.append(elapsed) }
        }
        printValues("OCR 960 × 600",times)
        #if !BASELINE
        Task.detached(priority:.userInitiated) { await CutoutEngine.prepare() }
        #endif
        try await Task.sleep(for:.milliseconds(600))
        for (w,h) in [(1050,670),(3840,2160)] {
            var analysis = [Double](), rendered = [Double](), previews = [Double]()
            for n in 0..<(w == 1050 ? 6 : 5) {
                let image = sample(w,h,text:false,index:n)
                let start = clock()
                let engine = CutoutEngine(image:image)
                let ids = try await engine.analyze()
                let found = (clock()-start)*1000
                #if !BASELINE
                if engine.usesPreview, let preview = await engine.preview(ids), preview.image.width > 0 {
                    previews.append((clock()-start)*1000)
                }
                #endif
                let output = try await engine.render(ids,cropped:true)
                let total = (clock()-start)*1000
                guard !ids.isEmpty,output.width>0,output.height<h else { throw SnapError("Incorrect bounds") }
                if n == 0 && w == 1050 { printValues("Initial cutout after 600 ms selection",[total]) }
                else { analysis.append(found);rendered.append(total) }
            }
            printValues("Vision \(w)",analysis)
            if !previews.isEmpty { printValues("Preview \(w)",previews) }
            printValues("Final \(w)",rendered)
        }
        label.stringValue += "\nComplete"
    }
}
