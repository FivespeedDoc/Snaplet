import AppKit
import UniformTypeIdentifiers
import ImageIO

struct SnapError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

enum Format: String, CaseIterable {
    case png, jpg, heic
    var type: UTType { self == .jpg ? .jpeg : (self == .heic ? .heic : .png) }
    var name: String { self == .jpg ? "JPEG" : rawValue.uppercased() }
    static var preferred: Format { Format(rawValue: UserDefaults.standard.string(forKey: "fileFormat") ?? "") ?? .png }
}

enum Images {
    // Both predictors are lossless. Limit ImageIO's row search to the two that
    // work well for UI edges, text, and photographic backgrounds.
    private static let pngOptions: [CFString: Any] = [
        kCGImagePropertyPNGDictionary: [
            kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_SUB | IMAGEIO_PNG_FILTER_UP
        ]
    ]
    static func data(_ image: CGImage, format: Format = .png) throws -> Data {
        let data = NSMutableData()
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.93,
                                      kCGImageDestinationBackgroundColor: CGColor(gray:1,alpha:1)]
        guard let dest = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil)
        else { throw SnapError(L("无法建立 \(format.name) 文件。","Couldn’t create a \(format.name) file.")) }
        CGImageDestinationAddImage(dest, image, (format == .png ? pngOptions : options) as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw SnapError(L("无法编码 \(format.name)，请尝试 PNG。","Couldn’t encode the image as \(format.name). Try PNG.")) }
        return data as Data
    }
    static func read(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src,0,nil)
    }
    static func readFile(_ file: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(file as CFURL,nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 64_000_000 / height,
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:max(width,height)] as CFDictionary)
        else { throw SnapError(L("无法读取图片或超过 6400 万像素。","The image is unreadable or exceeds 64 megapixels.")) }
        return image
    }
    static func combined(_ images: [CGImage], horizontal: Bool) throws -> CGImage {
        let w = horizontal ? images.map(\.width).reduce(0,+) : images.map(\.width).max() ?? 0
        let h = horizontal ? images.map(\.height).max() ?? 0 : images.map(\.height).reduce(0,+)
        guard w > 0, h > 0, w <= 64_000_000 / h, let context = bitmap(w,h) else { throw SnapError(L("拼图超过 6400 万像素。","The combined image exceeds 64 megapixels.")) }
        var offset = 0
        for image in images {
            let x = horizontal ? offset : (w-image.width)/2
            let y = horizontal ? (h-image.height)/2 : h-offset-image.height
            context.draw(image, in: CGRect(x:x, y:y, width:image.width, height:image.height))
            offset += horizontal ? image.width : image.height
        }
        guard let result = context.makeImage() else { throw SnapError(L("合并图片失败。","Couldn’t combine the images.")) }
        return result
    }
    static func bitmap(_ w: Int,_ h: Int) -> CGContext? {
        CGContext(data:nil, width:w, height:h, bitsPerComponent:8, bytesPerRow:0,
                  space:CGColorSpace(name:CGColorSpace.sRGB)!, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    static func thumbnail(_ image: CGImage, longest: CGFloat = 400) -> CGImage {
        let scale = min(1, longest / CGFloat(max(image.width,image.height)))
        let w = max(1,Int(CGFloat(image.width)*scale)), h = max(1,Int(CGFloat(image.height)*scale))
        guard let ctx = bitmap(w,h) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in:CGRect(x:0,y:0,width:w,height:h))
        return ctx.makeImage() ?? image
    }
    private static let fileDate: DateFormatter = {
        let date = DateFormatter()
        date.locale = Locale(identifier:"en_US_POSIX")
        date.timeZone = .autoupdatingCurrent
        date.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        return date
    }()
    static func name(_ ext: String) -> String {
        "Snaplet \(fileDate.string(from:Date())).\(ext)"
    }
    @MainActor static func chooseFolder() throws {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = L("选定位置","Choose Folder"); panel.message = L("自动保存后续截图到这个文件夹","Save future captures in this folder.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let bookmark = try folder.bookmarkData(options:[.withSecurityScope], includingResourceValuesForKeys:nil,relativeTo:nil)
        UserDefaults.standard.set(bookmark,forKey:"folder")
        UserDefaults.standard.set(folder.lastPathComponent,forKey:"folderName")
        UserDefaults.standard.set(true,forKey:"autosave")
    }
    static func autosave(_ data: Data, format: Format) throws {
        guard let mark = UserDefaults.standard.data(forKey:"folder") else { throw SnapError(L("请在设置里选择自动保存位置。","Choose an auto-save folder in Settings.")) }
        var stale = false
        let url = try URL(resolvingBookmarkData:mark, options:[.withSecurityScope,.withoutUI], relativeTo:nil,bookmarkDataIsStale:&stale)
        guard url.startAccessingSecurityScopedResource() else { throw SnapError(L("请重新选择自动保存位置。","Select the auto-save folder again.")) }
        defer { url.stopAccessingSecurityScopedResource() }
        if stale {
            let replacement = try url.bookmarkData(options:[.withSecurityScope],includingResourceValuesForKeys:nil,relativeTo:nil)
            UserDefaults.standard.set(replacement,forKey:"folder")
        }
        try saveUnique(data,to:url,filename:name(format.rawValue))
    }
    static func saveUnique(_ data:Data,to directory:URL,filename:String) throws {
        let original = directory.appendingPathComponent(filename)
        do { try data.write(to:original,options:.withoutOverwriting) }
        catch let error as CocoaError where error.code == .fileWriteFileExists {
            let suffix = UUID().uuidString.prefix(6)
            let fallback = original.deletingPathExtension().appendingPathExtension("\(suffix).\(original.pathExtension)")
            try data.write(to:fallback,options:.withoutOverwriting)
        }
    }
}

struct Shot: Identifiable {
    let id: UUID
    let date: Date
    // Keep one original per capture. HDR history must retain the HEIC
    // container intact, including the auxiliary ISO gain map.
    let original: Data
    let isHDR: Bool
    var type: UTType { isHDR ? .heic : .png }
    var suffix: String { isHDR ? "heic" : "png" }
    let small: CGImage
    let size: String
    init(image: CGImage, png: Data, id: UUID = UUID(), date: Date = Date()) {
        self.init(image:image,original:png,isHDR:false,id:id,date:date)
    }
    init(image: CGImage, original: Data, isHDR: Bool, id: UUID = UUID(), date: Date = Date()) {
        self.id = id; self.date = date; self.original = original; self.isHDR = isHDR
        small = Images.thumbnail(image)
        size = "\(image.width) × \(image.height)" + (isHDR ? " · HDR" : "")
    }
    func compatiblePNG() throws -> Data {
        if !isHDR { return original }
        guard let image = Images.read(original) else {
            throw SnapError(L("无法读取 HDR 截图。","Couldn’t read the HDR capture."))
        }
        return try Images.data(image)
    }
    // A preview belongs to the private history file itself. Removing the file
    // removes the cache as well. Copy and export can use the untouched original.
    private static let previewKey = "org.example.Snaplet.preview-v1"
    private static let limit = 128 * 1024
    static func cache(_ thumbnail:CGImage, at url:URL) {
        guard thumbnail.width <= 400, thumbnail.height <= 400,
              let bytes = try? Images.data(thumbnail), bytes.count <= limit else { return }
        bytes.withUnsafeBytes { buffer in
            _ = setxattr(url.path,previewKey,buffer.baseAddress,buffer.count,0,XATTR_NOFOLLOW)
        }
    }
    private static func cachedPreview(at url:URL) -> CGImage? {
        let length = getxattr(url.path,previewKey,nil,0,0,XATTR_NOFOLLOW)
        guard (1...limit).contains(length) else { return nil }
        var data = Data(count:length)
        let count = data.withUnsafeMutableBytes { buffer in
            getxattr(url.path,previewKey,buffer.baseAddress,buffer.count,0,XATTR_NOFOLLOW)
        }
        guard count == length, let image = Images.read(data),
              max(image.width,image.height) <= 400 else { return nil }
        return image
    }
    init?(file:URL,id:UUID,date:Date) {
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe),
              let image = Images.read(data), image.width <= 64_000_000 / max(1,image.height) else { return nil }
        self.id = id; self.date = date; self.original = data
        isHDR = file.pathExtension == "heic"
        size = "\(image.width) × \(image.height)" + (isHDR ? " · HDR" : "")
        if let cached = Self.cachedPreview(at:file) {
            small = cached
        } else {
            small = Images.thumbnail(image)
            Self.cache(small,at:file)
        }
    }

}

@MainActor final class History: ObservableObject {
    @Published private(set) var items: [Shot] = []
    let directory: URL
    private let defaults: UserDefaults
    @Published private(set) var loading = false
    private var generation = 0
    private var diskChecked = false
    var days: Int { defaults.integer(forKey:"historyDays") } // -1 off, 0 in memory, >0 disk
    init(directory: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.directory = directory ?? URL.applicationSupportDirectory.appendingPathComponent("Snaplet/Recent",isDirectory:true)
    }
    private func url(_ id: UUID, suffix:String) -> URL { directory.appendingPathComponent(id.uuidString + "." + suffix) }
    private func diskFiles() throws -> [URL] {
        if !FileManager.default.fileExists(atPath:directory.path) { return [] }
        return try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey]).filter {
            ["png","heic"].contains($0.pathExtension) && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
        }
    }
    // Only one restore runs at a time. Read on a worker and publish in batches,
    // so the first menu can open while older, uncached 4K captures are decoding.
    func load() async throws {
        guard !loading else { return }
        let retention = days
        guard retention > 0 else { try prune(); return }
        let token = generation
        let files = try diskFiles()
        guard !files.isEmpty else { return }
        loading = true
        defer { loading = false }
        let rows = files.compactMap { file -> (URL,Date,Int)? in
            guard let info = try? file.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]),
                  let date = info.contentModificationDate, let size = info.fileSize else { return nil }
            return (file,date,size)
        }.sorted { $0.1 > $1.1 }
        let existing = Set(items.map(\.id))
        var bytesLeft = 120_000_000 - items.reduce(0) { $0 + $1.original.count }
        var remaining = 30 - items.count
        var queue = [(URL,UUID,Date)]()
        for (file,date,bytes) in rows {
            guard let id = UUID(uuidString:file.deletingPathExtension().lastPathComponent), !existing.contains(id) else { continue }
            guard -date.timeIntervalSinceNow < Double(retention)*86400, remaining > 0, bytes <= bytesLeft else {
                try FileManager.default.removeItem(at:file)
                continue
            }
            queue.append((file,id,date))
            remaining -= 1
            bytesLeft -= bytes
        }
        for start in stride(from:0,to:queue.count,by:4) {
            try Task.checkCancellation()
            let batch = Array(queue[start...].prefix(4))
            let shots = await Task.detached(priority:.utility) {
                batch.map { file,id,date in autoreleasepool { Shot(file:file,id:id,date:date) } }
            }.value
            guard token == generation, days > 0 else { return }
            for (entry,shot) in zip(batch,shots) where shot == nil {
                if FileManager.default.fileExists(atPath:entry.0.path) { try FileManager.default.removeItem(at:entry.0) }
            }
            items.append(contentsOf:shots.compactMap { $0 })
            try prune()
        }
    }
    func add(_ shot: Shot) throws {
        guard days >= 0, shot.original.count <= 120_000_000 else { return }
        items.insert(shot,at:0)
        if days > 0 {
            diskChecked = false
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                     attributes:[.posixPermissions:0o700])
            var dir = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            let file = url(shot.id,suffix:shot.suffix)
            try shot.original.write(to:file,options:.atomic)
            let thumbnail = shot.small
            Task.detached(priority:.utility) { Shot.cache(thumbnail,at:file) }
        }
        try prune()
    }
    func prune() throws {
        let retention = days
        if retention <= 0 {
            if !diskChecked {
                generation &+= 1
                for file in try diskFiles() { try FileManager.default.removeItem(at:file) }
                diskChecked = true
            }
            if retention < 0 {
                if !items.isEmpty { items = [] }
                return
            }
        } else { diskChecked = false }
        var bytes = 0
        for (i,item) in items.enumerated() {
            bytes += item.original.count
            if i >= 30 || bytes > 120_000_000 || (retention > 0 && -item.date.timeIntervalSinceNow >= Double(retention)*86400) {
                try remove(item.id)
            }
        }
    }
    func remove(_ id: UUID) throws {
        for suffix in ["png","heic"] {
            let file = url(id,suffix:suffix)
            if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        }
        items.removeAll { $0.id == id }
    }
    func clear() throws {
        generation &+= 1
        for file in try diskFiles() { try FileManager.default.removeItem(at:file) }
        items = []
    }
}

