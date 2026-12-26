import AppKit
import SwiftUI

@main enum TestMain {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        try CaptureTests.run()
        print("PASS capture geometry / color / crop")
        try await GainMapTests.run()
        try EditorTests.run()
        print("PASS editor, privacy mask, undo, scaling and project")
        ScrollLayoutTests.run()
        try ScrollTests.run()
        print("PASS vertical and horizontal scrolling, sticky bars and rejected jumps")
        try await CutoutTests.run()
        print("PASS subject mask, alpha, selection, crop and cancellation")
        try await MovieExportTests.run()
        print("PASS trimming, GIF timing, whole-file export and cancellation")
        try await testData()
        try testLanguages()
        print("PASS system language, manual override, commands and labels")
        print("PASS formats, history lifecycle, shortcuts, recording configuration")
        try await RecognitionTests.run(allowUnavailableVision:ProcessInfo.processInfo.environment["SNAPLET_HEADLESS"] == "1")
        print("PASS OCR text layout")
        if ProcessInfo.processInfo.environment["SNAPLET_PREVIEW"] == "1" { try makePreview() }
    }

    @MainActor static func testData() async throws {
        let id = "Snaplet-tests-\(UUID().uuidString)"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let d = UserDefaults(suiteName:id)!
        defer {
            d.removePersistentDomain(forName:id)
            try? FileManager.default.removeItem(at:dir)
        }
        let ctx = Images.bitmap(324,128)!
        ctx.setFillColor(CGColor(srgbRed:0.11,green:0.6,blue:0.5,alpha:1)); ctx.fill(CGRect(x:0,y:0,width:324,height:128))
        let image = ctx.makeImage()!
        let png = try Images.data(image)
        precondition(png.prefix(4) == Data([0x89,0x50,0x4e,0x47]))
        let jpeg = try Images.data(image,format:.jpg)
        precondition(jpeg.prefix(2) == Data([255,216]))
        for data in [png,jpeg] {
            let read = Images.read(data)!
            precondition(read.width == 324 && read.height == 128)
        }
        // Verify lossless PNG row filtering with a nonuniform image in the same
        // color space, including a transparent patch and odd-sized rectangles.
        let rgba = Images.bitmap(385,211)!
        for y in 0..<211 {
            rgba.setFillColor(CGColor(srgbRed:CGFloat(y)/211,green:0.25,blue:0.7,alpha:1))
            rgba.fill(CGRect(x:0,y:y,width:385,height:1))
        }
        rgba.clear(CGRect(x:15,y:19,width:21,height:17))
        let rgbCopy = Images.read(try Images.data(rgba.makeImage()!))!
        let decoded = Images.bitmap(385,211)!
        decoded.draw(rgbCopy,in:CGRect(x:0,y:0,width:385,height:211))
        for y in 0..<211 {
            let a = rgba.data!.advanced(by:rgba.bytesPerRow*y)
            let b = decoded.data!.advanced(by:decoded.bytesPerRow*y)
            precondition(memcmp(a,b,385 * 4) == 0)
        }
        let mix = try Images.combined([image,image],horizontal:true)
        precondition(mix.width == 648 && mix.height == 128)
        let shot = Shot(image:image,png:png)
        let privateStore = History(directory:dir,defaults:d)
        try privateStore.add(shot)
        precondition(!FileManager.default.fileExists(atPath:dir.path) && privateStore.items.count == 1)
        d.set(-1,forKey:"historyDays")
        try privateStore.prune()
        precondition(privateStore.items.isEmpty)
        d.set(1,forKey:"historyDays")
        for _ in 0..<34 { try privateStore.add(Shot(image:image,png:png)) }
        precondition(privateStore.items.count == 30)
        let reopened = History(directory:dir,defaults:d)
        try await reopened.load()
        precondition(reopened.items.count == 30 && reopened.items.allSatisfy { $0.original == png })
        try await reopened.load()
        precondition(reopened.items.count == 30)
        precondition(Set(reopened.items.map(\.id)).count == 30)
        precondition(reopened.items.allSatisfy { $0.small.width == 324 && $0.small.height == 128 })
        try reopened.remove(reopened.items[0].id)
        precondition(reopened.items.count == 29)
        let old = Shot(image:image,png:png,date:Date(timeIntervalSinceNow:-2*86400))
        try reopened.add(old)
        precondition(!reopened.items.contains { $0.id == old.id })
        d.set(0,forKey:"historyDays"); try reopened.prune()
        let after = History(directory:dir,defaults:d)
        try await after.load()
        precondition(after.items.isEmpty && reopened.items.count == 29)
        try reopened.clear(); precondition(reopened.items.isEmpty)
        // Simulate an older PNG without an extended attribute. A second read
        // should be equivalent even if the volume does not support this cache.
        d.set(1,forKey:"historyDays")
        let uuid = UUID()
        let single = dir.appendingPathComponent(uuid.uuidString+".png")
        try png.write(to:single)
        for _ in 0..<2 {
            let restored = History(directory:dir,defaults:d)
            try await restored.load()
            precondition(restored.items.count == 1 && restored.items[0].id == uuid)
            precondition(restored.items[0].original == png && restored.items[0].size == "324 × 128")
            precondition(!restored.loading)
        }
        let cleaning = History(directory:dir, defaults:d)
        let inflight = Task { try await cleaning.load() }
        await Task.yield()
        try cleaning.clear()
        try await inflight.value
        precondition(cleaning.items.isEmpty && !FileManager.default.fileExists(atPath:single.path))
        try Images.saveUnique(png,to:dir,filename:"sample.png")
        try Images.saveUnique(jpeg,to:dir,filename:"sample.png")
        let saved = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
        let originalBytes = try Data(contentsOf:dir.appendingPathComponent("sample.png"))
        precondition(saved.count == 2 && originalBytes == png)
        precondition(Command.menu.rawValue == 13 && Command.cutout.defaultKey == nil)
        precondition(Command.allCases.allSatisfy { !$0.icon.isEmpty })
        let bindings = Command.allCases.compactMap(\.defaultKey)
        precondition(bindings.count == Set(bindings).count && bindings.allSatisfy(\.isValid))
        precondition(Command.area.defaultKey?.label == "⌃⇧4" && Command.movie.defaultKey?.label == "⌃⇧7")
        precondition(!BindingKey(code:54,flags:0).isValid)
        let standard = MovieOptions(defaults:d)
        precondition(standard.preferHEVC && standard.pipeline(nativeHEVC:true) == .nativeHEVC)
        precondition(standard.pipeline(nativeHEVC:false) == .writerHEVC)
        d.set("h264",forKey:"recordCodec")
        precondition(MovieOptions(defaults:d).pipeline(nativeHEVC:true) == .nativeAVC)
        d.set("hevc",forKey:"recordCodec")
        d.set(true,forKey:"microphone")
        precondition(MovieOptions(defaults:d).pipeline(nativeHEVC:false) == .writerHEVC)
        d.set(true,forKey:"systemAudio")
        precondition(MovieOptions(defaults:d).pipeline(nativeHEVC:false) == .nativeAVC)
        d.set(true,forKey:"gif")
        let gif = MovieOptions(defaults:d)
        precondition(!gif.systemAudio && !gif.microphone)
        d.set(false,forKey:"gif"); d.set(60,forKey:"fps"); d.set(3840,forKey:"edge")
        let options = MovieOptions(defaults:d)
        precondition(options.systemAudio && options.microphone && options.fps == 60)
        for (width,height) in [(7680,4320),(1921,1081),(1440,900),(4000,4000),(720,1280)] {
            let (w,h) = options.dimensions(width,height)
            precondition(w.isMultiple(of:2) && h.isMultiple(of:2) && w*h <= 8_294_400 &&
                         w <= width && h <= height && max(w,h) <= 3840)
        }
    }
    @MainActor static func testLanguages() throws {
        precondition(!AppLanguage.system.usesEnglish(preferredLanguages:["zh-Hant-HK","en-US"]))
        precondition(AppLanguage.system.usesEnglish(preferredLanguages:["en-GB","zh-Hans"]))
        precondition(AppLanguage.system.usesEnglish(preferredLanguages:["ja-JP"]))
        precondition(!AppLanguage.chinese.usesEnglish(preferredLanguages:["en"]))
        precondition(AppLanguage.english.usesEnglish(preferredLanguages:["zh"]))
        defer { L10n.apply(L10n.preference) }
        for lang in [AppLanguage.chinese,.english,.chinese] {
            L10n.apply(lang)
            let english = lang == .english
            for cmd in Command.allCases {
                precondition(cmd.label.unicodeScalars.allSatisfy(\.isASCII) == english)
                precondition(cmd.tileLabel.unicodeScalars.allSatisfy(\.isASCII) == english)
            }
            precondition(Command.display.tileLabel == (english ? "Full Screen" : "全屏"))
            precondition(BindingKey(code:49,flags:0).label == (english ? "Space" : "空格"))
            precondition(Command.area.defaultKey?.label == "⌃⇧4")
        }
    }
    @MainActor static func makePreview() throws {
        defer { L10n.apply(L10n.preference) }
        for lang in [AppLanguage.chinese,.english] {
            L10n.apply(lang)
            try renderMenu()
        }
    }
    @MainActor private static func renderMenu() throws {
        let app = SnapApp()
        app.shortcuts.previewDefaults()
        for scheme in [ColorScheme.light,.dark] {
            let base = Home(app:app)
                .background(scheme == .light ? Color(white:0.975) : Color(white:0.155))
                .environment(\.colorScheme,scheme).environment(\.locale,L10n.locale)
            let render = ImageRenderer(content:base)
            render.scale = 2
            if let image = render.cgImage {
                let stem = L10n.english ? ".build/MenuEN" : ".build/Menu"
                let url = URL(fileURLWithPath:stem + (scheme == .light ? ".png" : "Dark.png"))
                try Images.data(image).write(to:url)
                print("PASS rendered menu \(image.width)x\(image.height)")
            } else { throw SnapError("Render failed") }
        }
    }
}
