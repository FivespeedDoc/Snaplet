import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A single local file: SNAPLET1, two big-endian UInt32 byte counts, a JSON
/// edit list and the original PNG. Edits contain only values, never file URLs,
/// object archives, executable code or filenames to resolve.
enum EditorProject {
    private static let signature = Data("SNAPLET1".utf8)
    private static let maxJSON = 8 * 1024 * 1024
    private static let maxPNG = 264 * 1024 * 1024
    private static let maxActions = 2_048

    enum Failure: LocalizedError {
        case invalid, large, encoding

        var errorDescription: String? {
            switch self {
            case .invalid:
                return L("无法打开该项目。文件已损坏或格式版本不受支持。", "This project is damaged or uses an unsupported format.")
            case .large:
                return L("项目过大。原图最多支持 6400 万像素，可尝试减少标注或直接保存图片。",
                         "The project is too large. The original image can contain up to 64 million pixels. " +
                         "Try removing some annotations or saving the image directly.")
            case .encoding:
                return L("无法将原始截图写入项目，请尝试保存图片。",
                         "Couldn’t save the original screenshot in the project. Try saving the image directly.")
            }
        }
    }

    private enum Entry: Codable {
        case crop(CGRect)
        case frame(EditorFrame)
        case mark(EditorAnnotation.Shape, width: CGFloat, red: CGFloat, green: CGFloat, blue: CGFloat)

        init(_ change: EditorDocument.Change) throws {
            switch change {
            case .crop(let region): self = .crop(region)
            case .frame(let style): self = .frame(style)
            case .annotation(let annotation):
                guard let rgb = annotation.ink.usingColorSpace(.sRGB) else { throw Failure.encoding }
                self = .mark(annotation.shape, width: annotation.width, red: rgb.redComponent,
                             green: rgb.greenComponent, blue: rgb.blueComponent)
            }
        }

        func change(source: CGImage) throws -> EditorDocument.Change {
            switch self {
            case let .crop(rect): return .crop(rect)
            case let .frame(style): return .frame(style)
            case let .mark(shape, width, red, green, blue):
                if case let .mosaic(rect) = shape {
                    guard let mark = EditorAnnotation.pixelated(rect, source: source, width: width) else { throw Failure.invalid }
                    return .annotation(mark)
                }
                let ink = NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
                return .annotation(EditorAnnotation(shape: shape, ink: ink, width: width))
            }
        }
    }

    // Validate the whole history before rebuilding any mosaic samples.
    private static func validate(_ entries: [Entry], bounds: CGRect) throws {
        guard entries.count <= maxActions else { throw Failure.large }
        var points = 0, textBytes = 0, sampledArea: CGFloat = 0
        var area = bounds
        func valid(_ p: CGPoint) -> Bool {
            p.x >= area.minX && p.y >= area.minY && p.x <= area.maxX && p.y <= area.maxY
        }
        func validRect(_ rect: CGRect) -> Bool {
            rect.size.width > 0 && rect.size.height > 0 && area.contains(rect)
        }
        for entry in entries {
            switch entry {
            case let .crop(region):
                guard validRect(region), region.integral == region else { throw Failure.invalid }
                area = region
            case let .frame(style):
                guard (0...0.2).contains(style.padding), (0...0.15).contains(style.radius) else { throw Failure.invalid }
            case let .mark(shape, width, red, green, blue):
                guard (1...32).contains(width), [red, green, blue].allSatisfy({ (0...1).contains($0) }) else {
                    throw Failure.invalid
                }
                switch shape {
                case let .arrow(start, end):
                    guard valid(start), valid(end) else { throw Failure.invalid }
                case let .rectangle(rect), let .highlight(rect), let .cover(rect):
                    guard validRect(rect) else { throw Failure.invalid }
                case let .pen(path):
                    points += path.count
                    guard points <= 160_000 else { throw Failure.large }
                    guard !path.isEmpty, path.allSatisfy(valid) else { throw Failure.invalid }
                case let .text(pt, text):
                    textBytes += text.utf8.count
                    guard textBytes <= 65_536, text.utf8.count <= 8_192 else { throw Failure.large }
                    guard valid(pt), !text.isEmpty else { throw Failure.invalid }
                case let .number(pt, number):
                    guard valid(pt), (1...maxActions).contains(number) else { throw Failure.invalid }
                case let .mosaic(rect):
                    guard validRect(rect), rect.integral == rect else { throw Failure.invalid }
                    sampledArea += rect.width * rect.height
                    guard sampledArea <= 256_000_000 else { throw Failure.large }
                }
            }
        }
    }

    private static func checkImage(width: Int, height: Int) throws {
        guard width > 0, height > 0, max(width, height) <= 65_536, width <= 64_000_000 / height else {
            throw Failure.large
        }
    }

    static func encode(_ document: EditorDocument) throws -> Data {
        let image = document.image
        try checkImage(width: image.width, height: image.height)
        guard document.history.count <= maxActions else { throw Failure.large }
        let entries = try document.history.map(Entry.init)
        try validate(entries, bounds: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let json = try JSONEncoder().encode(entries)
        guard json.count <= maxJSON else { throw Failure.large }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.encoding }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        guard png.length <= maxPNG else { throw Failure.large }
        var data = signature
        data.reserveCapacity(16 + json.count + png.length)
        for count in [json.count, png.length] {
            withUnsafeBytes(of: UInt32(count).bigEndian) { data.append(contentsOf: $0) }
        }
        data.append(json)
        data.append(png as Data)
        return data
    }

    static func decode(_ data: Data) throws -> EditorDocument {
        guard data.count >= 16, data.starts(with: signature) else { throw Failure.invalid }
        let jsonBytes = data.dropFirst(8).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        let pngBytes = data.dropFirst(12).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        guard jsonBytes <= maxJSON, pngBytes <= maxPNG else { throw Failure.large }
        guard data.count == 16 + jsonBytes + pngBytes, pngBytes >= 33 else { throw Failure.invalid }
        let json = data.dropFirst(16).prefix(jsonBytes)
        let png = data.suffix(pngBytes)
        guard let entries = try? JSONDecoder().decode([Entry].self, from: json),
              png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]) else {
            throw Failure.invalid
        }
        let width = png.dropFirst(16).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        let height = png.dropFirst(20).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        try checkImage(width: width, height: height)
        try validate(entries, bounds: CGRect(x: 0, y: 0, width: width, height: height))
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.invalid }
        var document = EditorDocument(image: image)
        for entry in entries { document.apply(try entry.change(source: image)) }
        document.markSaved()
        return document
    }

    static func read(from url: URL) throws -> EditorDocument {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure.invalid
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        guard length <= UInt64(16 + maxJSON + maxPNG) else { throw Failure.large }
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: Int(length)), data.count == length else { throw Failure.invalid }
        return try decode(data)
    }
}
