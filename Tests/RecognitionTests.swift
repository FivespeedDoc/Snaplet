import AppKit
import CoreImage.CIFilterBuiltins
import Vision

@MainActor enum RecognitionTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func run(allowUnavailableVision: Bool = false) async throws {
        let longPage = CGRect(x:0,y:0,width:1200,height:13987)
        let tiles = Recognition.tiles(for:longPage)
        precondition(tiles.count > 1 && tiles.reduce(CGFloat(0)) { $0 + $1.core.height } == longPage.height)
        for (offset,tile) in tiles.enumerated() {
            precondition(tile.tile.contains(tile.core) && longPage.contains(tile.tile))
            if offset > 0 {
                precondition(tile.core.minY == tiles[offset-1].core.maxY)
                precondition(tile.tile.intersection(tiles[offset-1].tile).height == 320)
            }
        }
        let fragments: [Recognition.Fragment] = [
            (CGRect(x: 50, y: 50, width: 60, height: 14), "return"),
            (CGRect(x: 10, y: 10, width: 50, height: 14), "after"),
            (CGRect(x: 120, y: 51, width: 40, height: 14), "true"),
            (CGRect(x: 10, y: 70, width: 60, height: 14), "before"),
            (CGRect(x: 10, y: 30, width: 10, height: 14), "}")
        ]
        precondition(Recognition.layout([], preserveIndentation: true).isEmpty)
        precondition(Recognition.layout(fragments, preserveIndentation: false) == "before\nreturn true\n}\nafter")
        precondition(Recognition.layout(fragments, preserveIndentation: true) == "before\n    return true\n}\nafter")
        let spaced = Array(fragments.dropLast())
        precondition(Recognition.layout(spaced, preserveIndentation: true) == "before\n    return true\n\nafter")
        let splitChinese: [Recognition.Fragment] = [
            (CGRect(x: 36, y: 8, width: 30, height: 14), "识别"),
            (CGRect(x: 4, y: 9, width: 30, height: 14), "文字")
        ]
        precondition(Recognition.layout(splitChinese, preserveIndentation: false) == "文字识别")
        let bilingual = splitChinese + [
            (CGRect(x: 76, y: 7, width: 32, height: 14), "OCR"),
            (CGRect(x: 4, y: 31, width: 60, height: 14), "Review")
        ]
        precondition(Recognition.layout(bilingual, preserveIndentation: false) == "Review\n文字识别 OCR")
        precondition(Recognition.statistics("") == (0, 0))
        precondition(Recognition.statistics("中\r\nA\u{0301}👩‍💻\n") == (3, 5))
        let supported = ["en-US", "zh-Hant", "zh-Hans", "ja-JP"]
        precondition(Recognition.preferredLanguages(supported: supported) == ["zh-Hans", "zh-Hant", "en-US"])
        precondition(Recognition.preferredLanguages(supported: ["ja-JP", "en-US"]) == ["en-US"])
        precondition(Recognition.languages(for: "zh-Hans", supported: supported) == ["zh-Hans", "zh-Hant", "en-US"])
        precondition(Recognition.languages(for: "zh-Hant", supported: supported) == ["zh-Hant", "zh-Hans", "en-US"])
        precondition(Recognition.languages(for: "en-US", supported: supported) == ["en-US"])
        precondition(Recognition.languages(for: "zh-Hans", supported: ["zh-Hans", "en-US"]) == ["zh-Hans", "en-US"])
        precondition(Recognition.languages(for: "ko-KR", supported: supported) == nil)

        // Cancel before dispatch so this assertion doesn't need a working Vision model.
        let blank = try sample([])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await Recognition.scanner.read(blank)
        }
        do {
            _ = try await cancelled.value
            throw Failure("A cancelled recognition task returned a result")
        } catch is CancellationError {}

        do {
            try await integrationTests()
        } catch {
            let failure = error as NSError
            let unavailable = failure.domain == VNErrorDomain && (
                (failure.code == 8 && failure.localizedDescription.contains("CVPixelBuffer")) ||
                (failure.code == 9 && failure.localizedDescription.contains("failed to load ANE model"))
            )
            guard allowUnavailableVision && unavailable else { throw error }
            print("SKIP Vision integration tests (restricted host): \(failure.localizedDescription)")
        }
    }

    private static func integrationTests() async throws {
        // Preparing is optional and idempotent. The first actual read must use
        // its own pixels and leave the scanner ready for other languages.
        await Recognition.prepare()
        await Recognition.prepare()
        let image = try sample(["Local Capture", "System Window"])
        let lines = try await Recognition.text(in: image).lowercased().split(separator: "\n")
        guard lines.count == 2, lines[0].contains("capture"), lines[1].contains("window") else {
            throw Failure("Unexpected OCR line order: \(lines)")
        }
        let tall = CGContext(data:nil,width:960,height:4200,bitsPerComponent:8,bytesPerRow:0,
                             space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        tall.setFillColor(CGColor.white)
        tall.fill(CGRect(x:0,y:0,width:960,height:4200))
        for (text,y) in [("Alpha",3600),("Center",1600),("Omega",0)] {
            tall.draw(try sample([text]),in:CGRect(x:0,y:y,width:960,height:600))
        }
        let page = try await Recognition.scanner.read(tall.makeImage()!,using:.init(language:"en-US"))
        guard page.text.lowercased().split(separator:"\n") == ["alpha","center","omega"] else {
            throw Failure("Unexpected long document result: \(page.text)")
        }
        let blank = try await Recognition.text(in: sample([]))
        guard blank.isEmpty else { throw Failure("OCR returned text for a blank image: \(blank)") }

        let languages = await Recognition.scanner.languages
        if languages.contains("zh-Hans") {
            let chinese = try await Recognition.scanner.read(sample(["中文文字识别"]), using: .init(language: "zh-Hans"))
            guard chinese.text.replacingOccurrences(of: " ", with: "").contains("文字识别") else {
                throw Failure("Unexpected Chinese OCR result: \(chinese.text)")
            }
            if languages.contains("en-US") {
                let bilingual = try sample(["中文文字识别 Local Capture"])
                let automatic = try await Recognition.scanner.read(bilingual)
                let explicit = try await Recognition.scanner.read(bilingual, using: .init(language: "zh-Hans"))
                for result in [automatic, explicit] {
                    let normalized = result.text.lowercased().replacingOccurrences(of: " ", with: "")
                    guard normalized.contains("文字识别"), normalized.contains("capture") else {
                        throw Failure("Mixed Chinese/English OCR failed. Auto: \(automatic.text), zh-Hans: \(explicit.text)")
                    }
                }
            }
        }
        if languages.contains("zh-Hant"), languages.contains("en-US") {
            let traditional = try sample(["繁體中文測試 Local Capture"])
            let result = try await Recognition.scanner.read(traditional, using: .init(language: "zh-Hant"))
            let text = result.text.lowercased().replacingOccurrences(of: " ", with: "")
            guard text.contains("繁體中文"), text.contains("capture") else {
                throw Failure("Mixed traditional Chinese/English OCR failed: \(result.text)")
            }
        }

        let qr = CIFilter.qrCodeGenerator()
        let payload = "https://example.invalid/Snaplet?test=42"
        qr.message = Data(payload.utf8)
        let mixed = try sample(["Local Capture"], symbol: qr.outputImage)
        let decoded = try await Recognition.scanner.read(mixed)
        guard decoded.options.mode == .barcode, decoded.text == payload else {
            throw Failure("Expected QR payload in barcode mode, got \(decoded.text)")
        }
        let textOnly = try await Recognition.scanner.read(mixed, using: .init(mode: .text))
        guard textOnly.text.lowercased().contains("capture") else { throw Failure("Manual text mode ignored the label") }

        let barcode = CIFilter.code128BarcodeGenerator()
        barcode.message = Data("SNAPLET42".utf8)
        barcode.barcodeHeight = 50
        let labeled = try sample(["Local Capture"], symbol: barcode.outputImage)
        for options: Recognition.Options? in [nil, .init(mode: .barcode)] {
            let code = try await Recognition.scanner.read(labeled, using: options)
            guard code.options.mode == .barcode, code.text == "SNAPLET42" else {
                throw Failure("Unexpected Code 128 payload: \(code.text)")
            }
        }
        let none = try await Recognition.scanner.read(image, using: .init(mode: .barcode))
        guard none.text.isEmpty, none.options.mode == .barcode else {
            throw Failure("Explicit barcode mode returned plain text")
        }
    }

    private static func sample(_ lines: [String], symbol: CIImage? = nil) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: 960, height: 600)
        guard let context = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure("No bitmap context") }
        context.setFillColor(CGColor.white)
        context.fill(bounds)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 56, y: 490 - index * 96), withAttributes: [
                .font: NSFont.systemFont(ofSize: 52, weight: .medium), .foregroundColor: NSColor.black
            ])
        }
        if let symbol {
            guard let cg = CIContext().createCGImage(symbol, from: symbol.extent) else { throw Failure("No barcode bitmap") }
            let factor = min(800 / cg.width, 384 / cg.height)
            context.interpolationQuality = .none
            context.draw(cg, in: CGRect(x: 56, y: 56, width: cg.width * factor, height: cg.height * factor))
        }
        guard let result = context.makeImage() else { throw Failure("No sample image") }
        return result
    }
}
