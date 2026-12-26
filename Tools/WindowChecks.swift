import AppKit
import AVFoundation
import ScreenCaptureKit

// Only the synthetic window created below is eligible for this test.
// Never enumerate other apps, request screen permission or enable audio.
@main @MainActor final class WindowChecks: NSObject, NSApplicationDelegate {
    private let window = NSWindow(contentRect:NSRect(x:0,y:0,width:520,height:280),
                                  styleMask:[.titled,.closable],backing:.buffered,defer:false)
    private let label = NSTextField(wrappingLabelWithString:"Snaplet · HEVC")
    private var recorder: MovieRecorder?
    static func main() {
        let app = NSApplication.shared
        let delegate = WindowChecks()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        window.title = "Snaplet · HEVC window test"
        window.isReleasedWhenClosed = false
        label.frame = CGRect(x:24,y:54,width:472,height:206)
        label.font = .monospacedSystemFont(ofSize:16,weight:.medium)
        window.contentView?.addSubview(label)
        let close = NSButton(title:"Quit",target:self,action:#selector(quit))
        close.frame = CGRect(x:394,y:10,width:106,height:32)
        close.keyEquivalent = "q"
        close.keyEquivalentModifierMask = .command
        window.contentView?.addSubview(close)
        window.center()
        window.makeKeyAndOrderFront(nil)
        Task {
            var results = [String]()
            for automatic in [true,false] {
                let name = automatic ? "Auto" : "HW writer"
                do {
                    let info = try await check(nativeHEVCAllowed:automatic)
                    results.append("PASS · " + name + " · " + info)
                } catch { results.append(name + " failed · " + error.localizedDescription) }
            }
            window.backgroundColor = .windowBackgroundColor
            label.stringValue = results.joined(separator:"\n") + "\nOwn test window only. No audio."
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
    private func check(nativeHEVCAllowed:Bool) async throws -> String {
        try await Task.sleep(for:.milliseconds(250))
        let own = try await SCShareableContent.currentProcess
        guard let screen = window.screen, let source = own.windows.first(where:{
            $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == getpid()
        }) else { throw SnapError("No shareable test window in the current process.") }
        let suite = "SnapletWindowTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        prefs.setPersistentDomain(["recordCodec":"hevc","fps":30,"edge":1280,"systemAudio":false,
                                   "microphone":false,"movieCursor":false,"clicks":false],forName:suite)
        let options = MovieOptions(defaults:prefs)
        guard !options.microphone && !options.systemAudio && !options.cursor else { throw SnapError("Unexpected audio or cursor setting.") }
        let file:URL = try await withCheckedThrowingContinuation { continuation in
            let machine = MovieRecorder(options:options) { [weak self] result in
                self?.recorder = nil
                continuation.resume(with:result)
            }
            self.recorder = machine
            Task {
                await machine.begin(screen:screen,rect:nil,window:source,nativeHEVCAllowed:nativeHEVCAllowed)
                for frame in 0..<20 {
                    guard self.recorder === machine else { return }
                    self.label.stringValue = "Snaplet · HEVC · frame " + String(frame)
                    self.window.backgroundColor = NSColor(calibratedHue:Double(frame)/20,saturation:0.34,brightness:0.84,alpha:1)
                    try? await Task.sleep(for:.milliseconds(100))
                }
                machine.stop()
            }
        }
        defer { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
        let asset = AVURLAsset(url:file)
        guard let track = try await asset.loadTracks(withMediaType:.video).first,
              let desc = try await track.load(.formatDescriptions).first else { throw SnapError("Missing video track.") }
        let dimensions = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        let codec = CMFormatDescriptionGetMediaSubType(desc)
        guard codec == kCMVideoCodecType_HEVC, duration > 1.5 else {
            throw SnapError("Unexpected video codec or duration: \(codec), \(duration)")
        }
        let generator = AVAssetImageGenerator(asset:asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let first = try await generator.image(at:CMTime(seconds:0.3,preferredTimescale:600)).image
        let second = try await generator.image(at:CMTime(seconds:1.4,preferredTimescale:600)).image
        let frame1 = try Images.data(Images.thumbnail(first,longest:120))
        let frame2 = try Images.data(Images.thumbnail(second,longest:120))
        guard frame1 != frame2 else { throw SnapError("Frames were identical.") }
        return "\(file.lastPathComponent)\nhvc1 · \(Int(dimensions.width)) × \(Int(dimensions.height)) · \(String(format:"%.2f",duration)) s · frames differ"
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
