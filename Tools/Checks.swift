import AppKit
import AVFoundation
import ImageIO

// GUI integration runner. Only generated test patterns are used, never the screen or pasteboard.
@main @MainActor final class Checks: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let owner = Checks()
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }
    let label = NSTextField(wrappingLabelWithString:L("正在检查本机文字识别和视频导出…", "Checking OCR and video export…"))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:530),
                          styleMask:[.titled,.closable],backing:.buffered,defer:false)
    private func checkHEVC() async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:dir) }
        let sample = dir.appendingPathComponent("SampleHEVC.mp4")
        try await AccelerationChecks.makeHEVCSample(at:sample)
        return try await MovieExportTests.checkRecording(at:sample,hevc:true)
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        window.title = L("Snaplet · 本机测试", "Snaplet · Local Checks")
        label.frame = NSRect(x:22,y:48,width:656,height:470)
        label.font = .systemFont(ofSize:14)
        window.contentView!.addSubview(label)
        let button = NSButton(title:L("关闭", "Close"),target:self,action:#selector(quit))
        button.frame = NSRect(x:598,y:12,width:80,height:28)
        window.contentView!.addSubview(button)
        window.isReleasedWhenClosed = false
        window.center(); window.makeKeyAndOrderFront(nil)
        Task {
            do {
                try await RecognitionTests.run()
                label.stringValue = L("通过 · 中英文混排 OCR、长图、空白图片、二维码、条形码",
                                      "Passed · Chinese and English OCR, long and blank images, QR codes and barcodes")
                let canvas = Images.bitmap(960,600)!
                canvas.setFillColor(CGColor.white)
                canvas.fill(CGRect(x:0,y:0,width:960,height:600))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext:canvas,flipped:false)
                ("中文文字识别 Local Capture" as NSString).draw(at:CGPoint(x:45,y:300),withAttributes:[
                    .font:NSFont.systemFont(ofSize:52,weight:.medium),.foregroundColor:NSColor.black
                ])
                NSGraphicsContext.restoreGraphicsState()
                let sample = canvas.makeImage()!
                var timings = [Double]()
                for _ in 0..<7 {
                    let began = ProcessInfo.processInfo.systemUptime
                    let result = try await Recognition.text(in:sample)
                    let ms = 1000*(ProcessInfo.processInfo.systemUptime - began)
                    guard result.lowercased().contains("capture"),
                          result.replacingOccurrences(of:" ",with:"").contains("文字识别") else {
                        throw SnapError("Mixed text: " + result)
                    }
                    timings.append(ms)
                }
                label.stringValue += L("\n自动识别 960 × 600 · 7 次中位数 ", "\nOCR 960 × 600 · Median of 7 runs ") +
                    String(format:"%.1f ms",timings.sorted()[3])
                do {
                    let details = try await Task.detached { try AccelerationChecks.ocr(sample) }.value
                    label.stringValue += "\n" + details
                } catch { label.stringValue += "\nVision device test: \(error.localizedDescription)" }
            } catch { label.stringValue = L("识别失败 · ", "OCR failed · ") + error.localizedDescription }
            do {
                try await CutoutTests.run()
                label.stringValue += L("\n通过 · 抠图、透明度、主体选取和裁切","\nPassed · Cutout, alpha, subject selection and cropping")
            } catch { label.stringValue += L("\n抠图失败 · ","\nCutout failed · ") + error.localizedDescription }
            do {
                try await GainMapTests.run()
                label.stringValue += L("\n通过 · HDR 增益图、选区、导出和历史记录","\nPassed · HDR gain map, crop, export and history")
            } catch { label.stringValue += "\nHDR failed · " + error.localizedDescription }
            for codec in AccelerationChecks.Codec.allCases {
                do {
                    let details = try await Task.detached { try AccelerationChecks.codec(codec) }.value
                    label.stringValue += "\n" + details
                } catch {
                    label.stringValue += "\nVideoToolbox · \(codec.rawValue) · " +
                        L("硬件编码未通过 · ", "Hardware check failed · ") + error.localizedDescription
                }
            }
            do {
                try await MovieExportTests.run()
                label.stringValue += L("\n通过 · GIF 编码、时长、取消导出", "\nPassed · GIF encoding, timing and cancellation")
            } catch { label.stringValue += L("\n视频失败 · ", "\nVideo failed · ") + error.localizedDescription }
            do {
                let details = try await checkHEVC()
                label.stringValue += L("\n通过 · HEVC · ", "\nPassed · HEVC · ") + details
            } catch { label.stringValue += L("\nHEVC 失败 · ", "\nHEVC failed · ") + error.localizedDescription }
            do {
                guard let source = Bundle.main.url(forResource:"SampleClip",withExtension:"mp4") else {
                    throw SnapError(L("缺少 H.264 测试样本", "Missing H.264 test clip"))
                }
                let details = try await MovieExportTests.checkRecording(at:source)
                label.stringValue += L("\n通过 · H.264 · ", "\nPassed · H.264 · ") + details
            } catch { label.stringValue += L("\nH.264 失败 · ", "\nH.264 failed · ") + error.localizedDescription }
            do {
                let ctx = Images.bitmap(480,320)!
                ctx.setFillColor(CGColor(gray:0.5,alpha:1)); ctx.fill(CGRect(x:0,y:0,width:480,height:320))
                let encoded = try Images.data(ctx.makeImage()!,format:.heic)
                guard Images.read(encoded)?.width == 480 else { throw SnapError("HEIC") }
                label.stringValue += L("\n通过 · HEIC 编码和读回", "\nPassed · HEIC encoding and decoding")
            } catch { label.stringValue += L("\nHEIC 失败 · ", "\nHEIC failed · ") + error.localizedDescription }
            do {
                let summary = try await WriterChecks.run()
                label.stringValue += "\n" + summary
            } catch { label.stringValue += "\nHEVC Writer Failed · " + error.localizedDescription }
            label.stringValue += L("\n\n检查完成。只使用了合成样本。", "\n\nChecks complete. Only synthetic samples were used.")
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    @objc func quit() { NSApp.terminate(nil) }
}
