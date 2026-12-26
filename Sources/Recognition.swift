import Foundation
import Vision
import CoreML
import CoreText

enum Recognition {
    enum Mode: Int { case text, code, barcode }

    struct Options: Hashable {
        var mode: Mode = .text
        var language: String?
    }

    typealias Result = (options: Options, text: String)
    static let scanner = Scanner()

    // Assign only Vision's supported main stage. Language analysis, barcode
    // detection and postprocessing keep their own system compute policies.
    @discardableResult
    static func preferNeuralEngine(_ request:VNRecognizeTextRequest) -> Bool {
        guard let stages = try? request.supportedComputeStageDevices,
              let neural = stages[.main]?.first(where: { if case .neuralEngine = $0 { return true }; return false })
        else { return false }
        request.setComputeDevice(neural,for:.main)
        return true
    }

    static func text(in image: CGImage) async throws -> String {
        try await scanner.read(image).text
    }

    // Load Vision's models once using only synthetic pixels. A blank image
    // would stop at detection. Keep even the font work off the real scanner:
    // its first capture should never have to queue behind this warm-up.
    static func prepare() async {
        guard await scanner.beginPreparation(),
              let canvas = CGContext(data: nil, width: 480, height: 108,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        canvas.setFillColor(CGColor.white)
        canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        canvas.setFillColor(CGColor.black)
        let sample = NSAttributedString(string: "中文文字识别 Local Capture", attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Medium" as CFString, 30, nil)
        ])
        canvas.textPosition = CGPoint(x: 20, y: 40)
        CTLineDraw(CTLineCreateWithAttributedString(sample), canvas)
        if let image = canvas.makeImage() { _ = try? await Scanner().read(image) }
    }

    // Vision is synchronous. Keep its requests off the main actor and limit peak memory
    // when a second capture arrives while a large screenshot is still being processed.
    actor Scanner {
        private var startedTextRecognition = false

        fileprivate func beginPreparation() -> Bool {
            guard !startedTextRecognition, !Task.isCancelled else { return false }
            startedTextRecognition = true
            return true
        }

        // Preflight, live capture and the language menu use the same Vision revision.
        var languages: [String] { Self.availableLanguages }
        private static let availableLanguages: [String] = {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            let available = (try? request.supportedRecognitionLanguages()) ?? []
            let preferred = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
            return preferred.filter(available.contains) + available.filter { !preferred.contains($0) }
        }()

        // VNRequest isn't Sendable. Expose only the in-flight cancel operation to
        // other threads. Configuration, perform() and results stay on this actor.
        private struct Cancellation: @unchecked Sendable {
            private let requests: [VNRequest]
            init(_ requests: [VNRequest]) { self.requests = requests }
            func cancel() { for request in requests { request.cancel() } }
        }

        private func perform(_ requests: [VNRequest], on image: CGImage) async throws {
            let cancellation = Cancellation(requests)
            do {
                try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        try VNImageRequestHandler(cgImage: image, options: [:]).perform(requests)
                    }
                } onCancel: {
                    cancellation.cancel()
                }
            } catch {
                try Task.checkCancellation()
                throw error
            }
            try Task.checkCancellation()
        }

        private func decoded(_ request: VNDetectBarcodesRequest) -> Result {
            let symbols = (request.results ?? []).compactMap { code -> Fragment? in
                guard let payload = code.payloadStringValue, !payload.isEmpty else { return nil }
                return (code.boundingBox, payload)
            }
            let codes = rows(symbols).flatMap { $0.map(\.text) }
            return (Options(mode: .barcode), codes.joined(separator: "\n"))
        }

        private func barcodes(in image: CGImage) async throws -> Result {
            let request = VNDetectBarcodesRequest()
            try await perform([request], on: image)
            return decoded(request)
        }

        // Vision can schedule requests together and share one image cache. If a
        // payload wins, stop the text request without cancelling the caller.
        private func automatic(_ text: VNRecognizeTextRequest, on image: CGImage) async throws -> Result? {
            let cancellation = Cancellation([text])
            let barcode = VNDetectBarcodesRequest { request, error in
                guard error == nil, let scan = request as? VNDetectBarcodesRequest,
                      scan.results?.contains(where: { $0.payloadStringValue?.isEmpty == false }) == true else { return }
                cancellation.cancel()
            }

            do {
                try await perform([barcode, text], on: image)
            } catch {
                try Task.checkCancellation()
                // A failed sibling (including deliberately cancelled OCR) does
                // not invalidate the other request's results. If neither ran,
                // retry separately, preserving barcode priority.
                let result = decoded(barcode)
                if !result.text.isEmpty { return result }
                if text.results != nil { return nil }
                if barcode.results == nil, let retry = try? await barcodes(in: image), !retry.text.isEmpty {
                    return retry
                }
                throw error
            }
            let result = decoded(barcode)
            return result.text.isEmpty ? nil : result
        }

        // A nil selection means automatic mode, shared by the shortcut and review window.
        func read(_ image: CGImage, using selection: Options? = nil) async throws -> Result {
            try Task.checkCancellation()
            let options = selection ?? Options()
            if options.mode != .barcode { startedTextRecognition = true }
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let regions = Recognition.tiles(for: bounds)
            let batch = selection == nil && regions.count == 1
            // Full-page codes can cross tile boundaries. Release the full-page
            // cache before starting the first text tile on long screenshots.
            if options.mode == .barcode {
                return try await barcodes(in: image)
            }
            if selection == nil && !batch, let result = try? await barcodes(in: image), !result.text.isEmpty {
                return result
            }

            try Task.checkCancellation()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = options.mode == .text
            if let language = options.language,
               let selected = Recognition.languages(for: language, supported: languages) {
                request.recognitionLanguages = selected
            } else {
                // A Latin-heavy line can make Vision treat adjacent Chinese as
                // punctuation. Give mixed-script text an explicit language order.
                let preferred = Recognition.preferredLanguages(supported: languages)
                if !preferred.isEmpty { request.recognitionLanguages = preferred }
                request.automaticallyDetectsLanguage = true
            }
            var assignedANE = Recognition.preferNeuralEngine(request)
            // For scroll captures, keep text at the original resolution. Adjacent tiles
            // overlap so a line cut by a seam still has an uncut observation. Each tile
            // owns the lines whose centers fall inside its non-overlapping core.
            var fragments = [Fragment]()
            for (core,tile) in regions {
                // Let an interactive capture through while a long history entry is being indexed.
                if core.minY > 0 { await Task.yield() }
                try Task.checkCancellation()
                guard let part = tile == bounds ? image : image.cropping(to: tile) else {
                    throw NSError(domain: "Snaplet.OCR", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: L("无法读取长图分段。", "Couldn’t read part of the scrolling capture.")
                    ])
                }
                do {
                    if batch {
                        if let result = try await automatic(request, on: part) { return result }
                    } else {
                        try await perform([request], on: part)
                    }
                } catch {
                    // Retry a failed batch or unavailable device with a standalone
                    // text request on Vision's default device. Never retry a cancellation.
                    try Task.checkCancellation()
                    guard assignedANE || batch else { throw error }
                    assignedANE = false
                    request.setComputeDevice(nil,for:.main)
                    try await perform([request], on: part)
                }
                autoreleasepool {
                    for item in request.results ?? [] {
                        let local = VNImageRectForNormalizedRect(item.boundingBox,part.width,part.height)
                        let box = local.offsetBy(dx:tile.minX,dy:bounds.height-tile.maxY)
                        guard core.contains(CGPoint(x:box.midX,y:bounds.height-box.midY)),
                              let text = item.topCandidates(1).first?.string.trimmingCharacters(in:.whitespacesAndNewlines),
                              !text.isEmpty else { continue }
                        fragments.append((box,text))
                    }
                }
            }
            return (options, layout(fragments, preserveIndentation: options.mode == .code))
        }
    }

    // Keep recognition independent of the interface language. Vision expects the
    // selected Chinese script first when recognizing Chinese and English together.
    static func preferredLanguages(supported: [String]) -> [String] {
        ["zh-Hans", "zh-Hant", "en-US"].filter(supported.contains)
    }

    static func languages(for language: String, supported: [String]) -> [String]? {
        guard supported.contains(language) else { return nil }
        var selected = [language]
        if language == "zh-Hans" { selected.append("zh-Hant") }
        if language == "zh-Hant" { selected.append("zh-Hans") }
        if language != "en-US" { selected.append("en-US") }
        return selected.filter(supported.contains)
    }

    static func tiles(for bounds:CGRect) -> [(core:CGRect, tile:CGRect)] {
        guard bounds.height > 3200, bounds.height > bounds.width else { return [(bounds,bounds)] }
        let count = Int(ceil(bounds.height/2200))
        return (0..<count).map { i in
            let start = floor(bounds.height*CGFloat(i)/CGFloat(count))
            let end = floor(bounds.height*CGFloat(i+1)/CGFloat(count))
            let core = CGRect(x:0,y:start,width:bounds.width,height:end-start)
            return (core, core.insetBy(dx:0,dy:-160).intersection(bounds))
        }
    }

    typealias Fragment = (box: CGRect, text: String)

    private static func rows(_ fragments: [Fragment]) -> [[Fragment]] {
        // Vision coordinates start at bottom left. Group by vertical overlap before
        // sorting a row by x, so a small baseline drift can't reorder adjacent words.
        var rows = [[Fragment]]()
        for item in fragments.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let first = rows.last?.first?.box,
               min(first.maxY, item.box.maxY) - max(first.minY, item.box.minY) >= min(first.height, item.box.height) / 2 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        for index in rows.indices where rows[index].count > 1 {
            rows[index].sort { $0.box.minX < $1.box.minX }
        }
        return rows
    }

    static func layout(_ fragments: [Fragment], preserveIndentation: Bool) -> String {
        guard !fragments.isEmpty else { return "" }
        let ordered = rows(fragments)
        guard preserveIndentation else {
            var result = ""
            for row in ordered {
                if !result.isEmpty { result.append("\n") }
                result.append(row[0].text)
                for (left, right) in zip(row, row.dropFirst()) {
                    let close = right.box.minX - left.box.maxX < min(left.box.height, right.box.height) * 0.35
                    let adjacent = close && left.text.last?.isASCII == false && right.text.first?.isASCII == false
                    if !adjacent { result.append(" ") }
                    result.append(right.text)
                }
            }
            return result
        }

        // Estimate one monospace column from the median observed glyph width.
        // Short punctuation fragments (e.g. a lone brace) have unreliable widths.
        let widths = fragments.compactMap { item -> CGFloat? in
            let columns = item.text.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
            return columns >= 3 && item.box.width > 0 ? item.box.width / CGFloat(columns) : nil
        }.sorted()
        let origin = fragments.map(\.box.minX).min() ?? 0
        let pitch = widths.isEmpty ? (fragments.map(\.box.height).max() ?? 0) * 0.6 : widths[widths.count / 2]
        let gaps = zip(ordered, ordered.dropFirst()).map { $0[0].box.midY - $1[0].box.midY }.sorted()
        let spacing = gaps.isEmpty ? 0 : gaps[(gaps.count - 1) / 2]
        var result = ""
        for (index, row) in ordered.enumerated() {
            if index > 0 {
                result.append("\n")
                let distance = ordered[index - 1][0].box.midY - row[0].box.midY
                if spacing > 0, distance > spacing * 1.65 { result.append("\n") }
            }
            var end = origin
            for (column, item) in row.enumerated() {
                let gap = pitch > 0 ? ((item.box.minX - end) / pitch).rounded() : 0
                let spaces = max(column == 0 ? 0 : 1, min(256, gap))
                if spaces > 0 { result.append(String(repeating: " ", count: Int(spaces))) }
                result.append(item.text)
                end = item.box.maxX
            }
        }
        return result
    }

    static func statistics(_ text: String) -> (lines: Int, characters: Int) {
        var lines = text.isEmpty ? 0 : 1
        var characters = 0
        for character in text {
            if character.isNewline { lines += 1 }
            characters += 1
        }
        return (lines, characters)
    }
}
