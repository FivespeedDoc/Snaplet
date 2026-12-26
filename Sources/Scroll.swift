import simd
import SwiftUI
import ScreenCaptureKit

struct ScreenTarget {
    let filter: SCContentFilter
    let rect: CGRect
    let scale: CGFloat
    var width: Int { Int((rect.width * scale).rounded()) }
    var height: Int { Int((rect.height * scale).rounded()) }

    @MainActor static func resolve(screen: NSScreen, region: CGRect?, window: SCWindow? = nil,
                                   requiredExclusions: Set<CGWindowID> = []) async throws -> Self {
        if let window {
            let filter = SCContentFilter(desktopIndependentWindow:window)
            return Self(filter:filter, rect:filter.contentRect, scale:CGFloat(filter.pointPixelScale))
        }
        let list = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true)
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        guard let display = list.displays.first(where:{ $0.displayID == id }) else {
            throw SnapError(L("找不到目标显示器。", "The selected display is unavailable."))
        }
        let pid = getpid()
        let own = list.applications.filter { $0.processID == pid }
        let hideIcons = UserDefaults.standard.bool(forKey:"hideIcons")
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let excluded = hideIcons ? list.windows.filter {
            $0.windowLayer == iconLevel && $0.owningApplication?.bundleIdentifier == "com.apple.finder"
        } : []
        let filter: SCContentFilter
        if own.isEmpty {
            var ownWindows = list.windows.filter { $0.owningApplication?.processID == pid || requiredExclusions.contains($0.windowID) }
            let missing = requiredExclusions.subtracting(ownWindows.map(\.windowID))
            if !missing.isEmpty {
                let local = try await SCShareableContent.currentProcess
                ownWindows += local.windows.filter { missing.contains($0.windowID) }
                guard requiredExclusions.isSubset(of:ownWindows.map(\.windowID)) else {
                    throw SnapError(L("无法排除预览窗口，请重新框选。","Couldn’t exclude the preview. Select the area again."))
                }
            }
            filter = SCContentFilter(display:display,excludingWindows:ownWindows+excluded)
        } else {
            filter = SCContentFilter(display:display,excludingApplications:own,exceptingWindows:excluded)
        }
        let bounds = CGRect(origin:.zero,size:display.frame.size)
        let rect = bounds.intersection(region ?? bounds)
        guard rect.width >= 16 && rect.height >= 16 else { throw SnapError(L("请选择更大的范围。", "Select a larger area.")) }
        return Self(filter:filter,rect:rect,scale:CGFloat(filter.pointPixelScale))
    }
}

// Stretch only the cross-axis. Each row (or column) keeps its original pixel index.
struct ScrollSignature {
    typealias Row = SIMD64<UInt8>
    private typealias Probe = SIMD16<UInt8>
    let lines: Int
    let pixels: [Row]

    // ScreenCaptureKit delivers fresh sRGB BGRA buffers. Converting a new
    // full frame to gray before scaling is expensive. Reduce just the cross
    // axis in the native format first, leaving the original image untouched.
    private static func signatureSource(_ image: CGImage, horizontal: Bool) -> CGImage {
        let width = horizontal ? image.width : Row.scalarCount
        let height = horizontal ? Row.scalarCount : image.height
        guard image.width > width || image.height > height,
              image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.alphaInfo == .premultipliedFirst, image.bitmapInfo.contains(.byteOrder32Little),
              let space = image.colorSpace, space.name == CGColorSpace.sRGB,
              let context = CGContext(data:nil, width:width, height:height, bitsPerComponent:8,
                                      bytesPerRow:0, space:space, bitmapInfo:image.bitmapInfo.rawValue)
        else { return image }
        context.interpolationQuality = .medium
        context.setBlendMode(.copy)
        context.draw(image, in:CGRect(x:0,y:0,width:width,height:height))
        return context.makeImage() ?? image
    }

    init(image: CGImage, horizontal: Bool) throws {
        lines = horizontal ? image.width : image.height
        let height = lines, width = Row.scalarCount
        let source = Self.signatureSource(image, horizontal:horizontal)
        var bytes = [Row](repeating:.zero,count:height)
        try bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data:buf.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width,
                                      space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue)
            else { throw SnapError(L("无法处理长截图。", "Couldn’t process the scrolling capture.")) }
            ctx.interpolationQuality = .medium
            if horizontal {
                ctx.translateBy(x:0,y:CGFloat(height))
                ctx.rotate(by: -.pi / 2)
                ctx.draw(source, in:CGRect(x:0,y:0,width:height,height:width))
            } else { ctx.draw(source,in:CGRect(x:0,y:0,width:width,height:height)) }
        }
        pixels = bytes
    }
    // The outermost samples frequently include a scrollbar or window shadow.
    // Clamp outliers so one flashing caret cannot outweigh a full line of text.
    @inline(__always)
    private func difference(_ row: Int, _ other: Self, _ otherRow: Int) -> Int {
        let a = pixels[row], b = other.pixels[otherRow]
        var delta = simd_min(simd_max(a, b) &- simd_min(a, b), Row(repeating: 48))
        delta[0] = 0; delta[1] = 0; delta[62] = 0; delta[63] = 0
        // Four terms fit in one byte (4 × 48). Widen before summing all 60.
        let pairs = delta.lowHalf &+ delta.highHalf
        let groups = pairs.lowHalf &+ pairs.highHalf
        return Int(simd_reduce_add(SIMD16<UInt16>(truncatingIfNeeded: groups)))
    }

    // Pack the same 12 samples once per row, instead of gathering them for every offset.
    private static func probe(_ row: Row) -> Probe {
        Probe(row[2], row[7], row[12], row[17], row[22], row[27],
              row[32], row[37], row[42], row[47], row[52], row[57], 0, 0, 0, 0)
    }

    @inline(__always)
    private static func probeDifference(_ a: Probe, _ b: Probe) -> Int {
        let delta = simd_min(simd_max(a, b) &- simd_min(a, b), Probe(repeating: 48))
        return Int(simd_reduce_add(SIMD8<UInt16>(truncatingIfNeeded: delta.lowHalf &+ delta.highHalf)))
    }

    // A three-line edge that recurs elsewhere (a divider, grid line, etc.)
    // cannot independently establish the position of a short overlap.
    private func uniqueEdge(_ row: Int, in range: Range<Int>) -> Bool {
        let tolerance = Row.scalarCount - 4
        for other in range where abs(other - row) > 2 {
            if difference(row, self, other) <= tolerance,
               difference(row - 1, self, other - 1) <= tolerance,
               difference(row + 1, self, other + 1) <= tolerance { return false }
        }
        return true
    }

    func advance(to next: Self, onUnchanged: () -> Void = {}) -> Int? {
        guard pixels != next.pixels else { onUnchanged(); return nil }
        guard lines >= 64, lines == next.lines else { return nil }
        let columns = Row.scalarCount - 4
        let stationary = (0..<lines).map { difference($0, next, $0) }
        // Detect fixed toolbars on each end independently. Cap the mask so
        // white page margins can't hide all of a sparse document.
        let limit = lines / 6
        let head = stationary.prefix(limit).prefix { $0 < 12 }.count
        let foot = stationary.suffix(limit).reversed().prefix { $0 < 12 }.count
        let start = min(limit, max(lines / 48, head + 2))
        let end = lines - min(limit, max(lines / 48, foot + 2))
        let moving = end - start
        let regularLimit = min(lines * 3 / 4, moving - max(16, lines / 8))
        // A 90% advance leaves about 6% after masking both outer margins.
        // Keep the midpoint seam inside moving content on both frames.
        let shortLimit = min(lines * 9 / 10, moving - max(24, moving / 17))
        let maxShift = min(max(regularLimit, shortLimit), lines - 2 * max(start, lines - end) - 2)
        guard maxShift > 0, stationary[start..<end].reduce(0, +) > (end - start) * 3 else { return nil }

        // A uniform grid can sample nothing but whitespace. Instead, take the
        // strongest vertical edge in each band of *both* frames. A white-on-white
        // overlap with no shared features must never count as a perfect match.
        func features(_ signature: Self) -> (rows: [Int], contrast: [Int]) {
            var texture = [Int](repeating: 0, count: lines)
            var rows = [Int]()
            let span = max(1, (end - start) / 56)
            var first = start + 1
            while first < end {
                var strongest = 16, chosen = 0
                for row in first..<min(first + span, end) {
                    let contrast = signature.difference(row, signature, row - 1)
                    texture[row] = contrast
                    if contrast > strongest {
                        strongest = contrast
                        chosen = row
                    }
                }
                if chosen > 0 { rows.append(chosen) }
                first += span
            }
            return (rows, texture)
        }
        let before = features(self), after = features(next)
        guard !before.rows.isEmpty, !after.rows.isEmpty else { return nil }
        let left = pixels.map(Self.probe), right = next.pixels.map(Self.probe)
        var candidates = [(shift: Int, score: Double)]()
        var short = [(shift: Int, score: Double)]()
        for shift in 1...maxShift {
            var sum = 0, count = 0
            for row in after.rows {
                if row + shift >= end { break }
                sum += Self.probeDifference(left[row + shift], right[row])
                count += 1
            }
            guard count > 0 else { continue }
            let forwardCount = count
            for row in before.rows.reversed() {
                if row - shift < start { break }
                sum += Self.probeDifference(left[row], right[row - shift])
                count += 1
            }
            guard count > forwardCount else { continue }
            let score = Double(sum) / Double(count * (columns / 5))
            if shift <= regularLimit {
                if score < 12 { candidates.append((shift, score)) }
            } else if score < 6 { short.append((shift, score)) }
        }

        // A single matching label can fill most of a tiny overlap. Require
        // independent anchors near both ends, unique in each full viewport.
        func anchor<S: Sequence>(in rows: S, shift: Int) -> Int? where S.Element == Int {
            var tried = 0
            for row in rows {
                let strength = min(before.contrast[row + shift], after.contrast[row])
                guard strength > columns, difference(row + shift, next, row) <= columns else { continue }
                if uniqueEdge(row + shift, in: start..<end), next.uniqueEdge(row, in: start..<end) { return row }
                tried += 1
                if tried == 8 { break }
            }
            return nil
        }

        // Test every overlapping line at the most plausible offsets. Compare
        // against the no-motion error in these same two bands, not elsewhere.
        candidates.sort { $0.score < $1.score }
        short.sort { $0.score < $1.score }
        var matches = [(shift: Int, score: Double)]()
        for (shift, _) in candidates.prefix(12) + short.prefix(6) {
            var error = 0, baseline = 0, edges = 0, aligned = 0
            for row in start..<(end - shift) {
                let delta = difference(row + shift, next, row)
                error += delta
                baseline += stationary[row + shift] + stationary[row]
                let first = before.contrast[row + shift], second = after.contrast[row]
                if row > start, max(first, second) > columns {
                    edges += 1
                    if delta <= columns, min(first, second) > 16 { aligned += 1 }
                }
            }
            let score = Double(error) / Double(columns * (end - shift - start))
            guard aligned >= 2, aligned * 5 >= edges * 3, score < 2.0,
                  Double(error) * 2 < Double(baseline) * 0.53 else { continue }
            if shift > regularLimit {
                let overlap = moving - shift, third = overlap / 3
                guard aligned >= 5, aligned * 5 >= edges * 4, score < 1.0,
                      let first = anchor(in: (start + 1)..<(start + third), shift: shift),
                      let last = anchor(in: ((end - shift - third)..<(end - shift)).reversed(), shift: shift),
                      last - first >= max(18, overlap / 2) else { continue }
            }
            matches.append((shift, score))
        }
        guard let best = matches.min(by: { $0.score < $1.score }) else { return nil }
        // Multiple equally convincing offsets usually indicate a repeated row or grid.
        if matches.contains(where: { abs($0.shift - best.shift) > 2 && $0.score <= best.score * 1.15 + 0.04 }) {
            return nil
        }
        return best.shift
    }
}

final class ScrollStrip {
    let horizontal: Bool
    private var previous: ScrollSignature?
    private var tail: CGImage?
    private var parts: [CGImage] = []
    private var tailStart = 0
    private var previewPrefix: (image: CGImage, count: Int, length: Int)?
    private(set) var unchanged = false
    private(set) var length = 0
    init(horizontal: Bool) { self.horizontal = horizontal }
    func append(_ frame: CGImage) throws -> Bool {
        unchanged = false
        let cross = horizontal ? frame.height : frame.width
        let extent = horizontal ? frame.width : frame.height
        guard extent <= 56_000_000 / cross, extent <= 60_000 else {
            throw SnapError(L("所选区域过大，请缩小范围。", "The selection is too large. Select a smaller area."))
        }
        if let tail, tail.width != frame.width || tail.height != frame.height {
            throw SnapError(L("截图区域大小发生了变化。", "The capture area changed size."))
        }
        let next = try ScrollSignature(image:frame,horizontal:horizontal)
        guard let previous, let tail else {
            self.previous = next; self.tail = frame; length = next.lines
            return true
        }
        guard let advance = previous.advance(to:next, onUnchanged: { unchanged = true }) else { return false }
        guard (length + advance) <= 56_000_000 / cross && length+advance <= 60_000 else {
            throw SnapError(L("已达到长图尺寸上限，请点击完成。", "The capture reached its size limit. Click Finish."))
        }
        // While the existing seam is still near the center, the latest frame
        // covers the entire uncommitted tail. Avoid allocating a slice per pixel.
        if tailStart - advance >= max(extent / 3, extent / 2 - 64) {
            tailStart -= advance
            self.previous = next; self.tail = frame; length += advance
            return true
        }
        // Cut the seam inside the overlap, away from fixed toolbars and edge shadows.
        let inset = (next.lines - advance) / 2
        let offset = tailStart
        let count = advance + inset - offset
        let rect = horizontal ? CGRect(x:offset,y:0,width:count,height:cross) : CGRect(x:0,y:offset,width:cross,height:count)
        guard let slice = tail.cropping(to:rect), let ctx = Images.bitmap(slice.width,slice.height) else {
            throw SnapError(L("无法裁切重叠区域。", "Couldn’t crop the overlapping area."))
        }
        ctx.draw(slice,in:CGRect(origin:.zero,size:rect.size))
        guard let part = ctx.makeImage() else { throw SnapError(L("没有足够内存拼接截图。", "Not enough memory to stitch the capture.")) }
        parts.append(part)
        tailStart = inset
        self.previous = next; self.tail = frame; length += advance
        return true
    }
    private func remainingTail(_ tail: CGImage) -> CGImage? {
        let inset = tailStart
        if inset == 0 { return tail }
        let rect = horizontal ? CGRect(x:inset,y:0,width:tail.width-inset,height:tail.height)
                              : CGRect(x:0,y:inset,width:tail.width,height:tail.height-inset)
        return tail.cropping(to:rect)
    }

    // The newest frame is provisional. Cache just the committed part of the
    // thumbnail so the next frame can replace the old footer at the exact seam.
    func preview() -> CGImage? {
        guard let tail, let rest = remainingTail(tail) else { return nil }
        let cross = horizontal ? tail.height : tail.width
        var scale = min(1, 420 / CGFloat(cross))
        // Shrink in steps to avoid filtering the cached pixels on every tick.
        while CGFloat(length) * scale > 2560 { scale /= 2 }
        if parts.isEmpty && scale == 1 { return tail }
        func scaled(_ value: Int) -> Int { Int((CGFloat(value) * scale).rounded()) }
        let breadth = max(1, scaled(cross)), extent = max(1, scaled(length))
        guard let ctx = Images.bitmap(horizontal ? extent : breadth, horizontal ? breadth : extent) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.setBlendMode(.copy)

        // Round absolute boundaries, so many subpixel advances cannot drift.
        var offset = 0
        func draw(_ image: CGImage, span: Int) {
            let start = scaled(offset)
            offset += span
            let end = offset == length ? extent : scaled(offset)
            guard end > start else { return }
            let rect = horizontal ? CGRect(x:start,y:0,width:end-start,height:breadth)
                                  : CGRect(x:0,y:extent-end,width:breadth,height:end-start)
            ctx.draw(image, in:rect)
        }
        if let prefix = previewPrefix { draw(prefix.image, span:prefix.length) }
        for part in parts.dropFirst(previewPrefix?.count ?? 0) {
            draw(part, span:horizontal ? part.width : part.height)
        }
        let committed = offset
        draw(rest, span:length-committed)
        guard let image = ctx.makeImage() else { return nil }
        let pixels = scaled(committed)
        if pixels > 0, previewPrefix?.count != parts.count {
            let rect = CGRect(x:0,y:0,width:horizontal ? pixels : breadth,height:horizontal ? breadth : pixels)
            if let prefix = image.cropping(to:rect) {
                previewPrefix = (prefix, parts.count, committed)
            }
        }
        return image
    }

    func result() throws -> CGImage {
        guard let tail else { throw SnapError(L("没有可供拼接的画面。", "There are no frames to stitch.")) }
        if parts.isEmpty { return tail }
        guard let rest = remainingTail(tail) else { throw SnapError(L("无法裁切末尾画面。", "Couldn’t crop the last frame.")) }
        return try Images.combined(parts+[rest],horizontal:horizontal)
    }
}

@MainActor final class ScrollSession: ObservableObject {
    private enum Status { case preparing, moving, retry, displayChanged, stopped, finishing }
    private var hud: ScrollHUD?
    private var task: Task<Void,Never>?
    private var done: ((Result<CGImage?,Error>) -> Void)?
    @Published private var status = Status.preparing {
        didSet { syncOutline() }
    }
    @Published private(set) var paused = false {
        didSet { syncOutline() }
    }
    @Published private(set) var collapsed = false
    @Published var showingLatest = false
    private struct Update {
        let length: Int
        // Share the strip's existing tail for zoom, even if the overview
        // is only a few pixels wide. No extra full-resolution bitmap.
        let latest: CGImage
        let image: CGImage?
    }
    @Published private var progress: Update?
    var length: Int { progress?.length ?? 0 }
    var previewImage: CGImage? { progress?.image }
    var displayedImage: CGImage? {
        showingLatest ? progress?.latest : (previewImage ?? progress?.latest)
    }
    var visibleFraction: CGFloat {
        guard let progress, !showingLatest, progress.image != nil else { return 1 }
        let extent = horizontal ? progress.latest.width : progress.latest.height
        return min(1,CGFloat(extent) / CGFloat(max(1,progress.length)))
    }
    var pixelSize: String {
        guard let progress else { return L("准备中…","Preparing…") }
        let width = horizontal ? length : progress.latest.width
        let height = horizontal ? progress.latest.height : length
        return "\(width) × \(height) px"
    }
    var finishRequested: Bool { status == .finishing }
    private var observers: [(NotificationCenter,NSObjectProtocol)] = []
    private var pending: CheckedContinuation<CGImage?,Error>?
    private var waiting: CheckedContinuation<Void,Never>?
    private var requestID = UUID()
    private var timeout: Task<Void,Never>?
    private var revision = 0
    private var suspended = false
    var stopped: Bool { status == .displayChanged || status == .stopped }
    var warning: Bool { status == .retry || stopped || paused }
    var label: String {
        if paused { return L("已暂停", "Paused") }
        switch status {
        case .preparing: return L("实时预览", "Live Preview")
        case .moving: return horizontal ? L("向右滚动", "Scroll right") : L("向下滚动", "Scroll down")
        case .retry: return L("未接上，稍微回滚", "Scroll back slightly")
        case .displayChanged: return L("屏幕已变更，请完成", "Display changed")
        case .stopped: return L("已停止，可完成截图", "Capture stopped")
        case .finishing: return L("正在合并…", "Stitching…")
        }
    }
    private func syncOutline() {
        hud?.updateOutline(visible:!suspended && !finishRequested && !stopped, warning:warning)
    }
    func togglePreview() {
        collapsed.toggle()
        hud?.resize(collapsed:collapsed)
    }

    private var stream: ScrollStream?
    private var fallback = false
    #if TESTS
    var usingStream: Bool { stream?.receivedFrame == true }
    #endif

    private func stopReading(drain: Bool = false) {
        retryTask?.cancel()
        retryTask = nil
        stream?.close()
        if !drain { stream = nil }
        endRead(requestID)
    }

    private func nextCapture(_ filter:SCContentFilter, config:SCStreamConfiguration) async throws -> CGImage? {
        if !fallback {
            let token = revision
            do {
                if stream == nil { stream = try ScrollStream(filter:filter,configuration:config) }
                return try await stream?.next()
            } catch {
                try Task.checkCancellation()
                guard !paused, !stopped, !finishRequested, token == revision else { return nil }
                // Never restart automatically after a running stream stops.
                // Keep the existing image available for Finish instead.
                if stream?.receivedFrame == true { throw error }
                stopReading()
                fallback = true
            }
        }
        // Retain compatibility on drivers that cannot start a stream.
        if length > 0 { try await Task.sleep(for:.milliseconds(24)) }
        guard !paused, !stopped, !finishRequested else { return nil }
        return try await read(filter,config:config)
    }


    private func read(_ filter:SCContentFilter,config:SCStreamConfiguration) async throws -> CGImage? {
        try await withCheckedThrowingContinuation { next in
            let id = UUID()
            requestID = id
            pending = next
            timeout = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(8)) } catch { return }
                self?.endRead(id,error:SnapError(L("读取画面超时。", "Screen capture timed out.")))
            }
            SCScreenshotManager.captureImage(contentFilter:filter,configuration:config) { [weak self] image,error in
                Task { @MainActor in self?.endRead(id,image:image,error:error) }
            }
        }
    }
    private func endRead(_ id:UUID,image:CGImage? = nil,error:Error? = nil) {
        guard id == requestID,let next = pending else { return }
        pending = nil; timeout?.cancel(); timeout = nil
        if let error { next.resume(throwing:error) }
        else { next.resume(returning:image) }
    }
    private func observe(_ center:NotificationCenter,_ name:Notification.Name,halt:Bool) {
        let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,self.done != nil,!self.finishRequested else { return }
                if self.length == 0 { self.cancel(); return }
                self.revision += 1
                self.stopReading()
                self.suspended = true
                if halt {
                    self.status = .displayChanged; self.paused = false
                    self.hud?.recoverControls()
                } else if !self.stopped { self.paused = true }
            }
        }
        observers.append((center,token))
    }
    let horizontal: Bool
    init(horizontal: Bool) { self.horizontal = horizontal }

    private func present(screen:NSScreen, rect:CGRect, done:@escaping (Result<CGImage?,Error>) -> Void) {
        self.done = done
        observe(.default,NSApplication.didChangeScreenParametersNotification,halt:true)
        for name in [NSWorkspace.activeSpaceDidChangeNotification,NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.willSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            observe(NSWorkspace.shared.notificationCenter,name,halt:false)
        }
        let language = NotificationCenter.default.addObserver(forName:L10n.didChange,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
        observers.append((.default,language))
        let display = ScrollHUD(session:self, screen:screen, rect:rect)
        hud = display
        display.show()
    }

    func start(screen:NSScreen, rect:CGRect, done:@escaping (Result<CGImage?,Error>) -> Void) {
        present(screen:screen, rect:rect, done:done)
        // Register both windows before resolving the display filter, even for
        // a full-screen selection where placing controls outside is impossible.
        let exclusions = hud?.windowIDs ?? []
        task = Task {
            do {
                let target = try await ScreenTarget.resolve(screen:screen,region:rect,requiredExclusions:exclusions)
                try Task.checkCancellation()
                let config = SCStreamConfiguration()
                config.sourceRect = target.rect
                config.width = target.width; config.height = target.height; config.showsCursor = false
                guard min(target.width,target.height) >= 64 else {
                    throw SnapError(L("长截图区域至少需要 64 × 64 像素。", "Select an area of at least 64 × 64 pixels."))
                }
                try await collect { try await self.nextCapture(target.filter,config:config) }
            } catch { complete(.failure(error)) }
        }
    }

    #if TESTS
    private(set) var acceptedFrames = 0
    func startWindowTest(screen:NSScreen, rect:CGRect, filter:SCContentFilter, width:Int, height:Int,
                         done:@escaping (Result<CGImage?,Error>) -> Void) {
        present(screen:screen,rect:rect,done:done)
        task = Task {
            let config = SCStreamConfiguration()
            config.width = width; config.height = height; config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
            config.includeChildWindows = false
            do { try await collect { try await self.nextCapture(filter,config:config) } }
            catch { complete(.failure(error)) }
        }
    }
    func seedForTesting(_ image:CGImage) {
        progress = Update(length:horizontal ? image.width : image.height,latest:image,image:image)
        status = .moving
    }
    var overlayVisible: Bool { hud?.overlayVisible == true }
    var controlsVisible: Bool { hud?.controlsVisible == true }
    var selectionFrame: CGRect { hud?.selection ?? .null }
    func startForTesting(screen:NSScreen, rect:CGRect, nextFrame:@escaping @MainActor () -> CGImage?,
                         done:@escaping (Result<CGImage?,Error>) -> Void) {
        present(screen:screen,rect:rect,done:done)
        task = Task {
            do {
                try await collect {
                    try await Task.sleep(for:.milliseconds(32))
                    return nextFrame()
                }
            }
            catch { complete(.failure(error)) }
        }
    }
    #endif

    // Keep image work off the main actor. The capture callback copies only
    // the requested pixels, so the compositor can recycle its surface while
    // this actor verifies overlap and commits a strip.
    private actor Assembler {
        let strip: ScrollStrip
        var latest: CGImage?
        init(horizontal:Bool) { strip = ScrollStrip(horizontal:horizontal) }

        enum Change { case accepted(Int), unchanged, rejected }
        func append(_ frame:CGImage) throws -> Change {
            try Task.checkCancellation()
            return try autoreleasepool {
                guard try strip.append(frame) else { return strip.unchanged ? .unchanged : .rejected }
                latest = frame
                return .accepted(strip.length)
            }
        }
        func snapshot() -> Update? {
            guard !Task.isCancelled, let latest else { return nil }
            return autoreleasepool { Update(length:strip.length,latest:latest,image:strip.preview()) }
        }
        func finish() throws -> CGImage {
            try Task.checkCancellation()
            return try strip.result()
        }
    }

    // Coalesce only UI refreshes. Always deliver the trailing update even
    // when the stream stops sending frames as soon as scrolling ends.
    private var newestLength = 0
    private var previewTask: Task<Void,Never>?
    private var retryTask: Task<Void,Never>?
    private func requestPreview(_ assembler:Assembler) {
        guard previewTask == nil, !finishRequested, done != nil else { return }
        let delay = collapsed ? 150 : 65
        previewTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
            guard let update = await assembler.snapshot(), let self, !Task.isCancelled,
                  done != nil, !finishRequested else { return }
            progress = update
            previewTask = nil
            if newestLength > update.length { requestPreview(assembler) }
        }
    }

    private func trackMismatch() {
        guard retryTask == nil, status != .retry else { return }
        // A single intermediate animation frame may be unmatchable. If it
        // was a real jump, warn even when there are no more incoming frames.
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(280)) } catch { return }
            guard let self else { return }
            retryTask = nil
            if !paused, !stopped, !finishRequested, done != nil { status = .retry }
        }
    }

    private func collect(nextFrame:@MainActor () async throws -> CGImage?) async throws {
        let assembler = Assembler(horizontal:horizontal)
        while !Task.isCancelled && (!finishRequested || stream != nil) {
            if paused || stopped {
                await withCheckedContinuation { waiting = $0 }
                continue
            }
            let before = revision
            do {
                let frame = try await nextFrame()
                try Task.checkCancellation()
                guard !paused, !stopped, before == revision else { continue }
                if finishRequested && (stream == nil || frame == nil) { break }
                guard let frame else { throw SnapError(L("没有可用的画面。", "No frame was available.")) }
                let change = try await assembler.append(frame)
                try Task.checkCancellation()
                if case .accepted(let current) = change {
                    #if TESTS
                    acceptedFrames += 1
                    #endif
                    newestLength = current
                    if progress == nil {
                        let initial = await assembler.snapshot()
                        try Task.checkCancellation()
                        progress = initial
                    } else { requestPreview(assembler) }
                }
                guard !stopped, !paused, !finishRequested, before == revision else { continue }
                switch change {
                case .accepted, .unchanged:
                    retryTask?.cancel()
                    retryTask = nil
                    if status != .moving { status = .moving }
                case .rejected:
                    trackMismatch()
                }
            } catch {
                if length == 0 { throw error }
                if finishRequested { break }
                guard !stopped, !paused, before == revision, !Task.isCancelled else { continue }
                stopReading()
                status = .stopped
            }
        }
        try Task.checkCancellation()
        let result = try await assembler.finish()
        try Task.checkCancellation()
        complete(.success(result))
    }

    func togglePause() {
        guard !stopped, !finishRequested, length > 0 else { return }
        revision += 1
        if paused { suspended = false }
        paused.toggle()
        if paused { stopReading() }
        else { wake() }
    }
    private func wake() {
        waiting?.resume()
        waiting = nil
    }
    func cancel() { task?.cancel(); complete(.success(nil)) }
    func finish() {
        guard length > 0, !finishRequested else { return }
        status = .finishing
        paused = false
        // End acquisition now, but stitch frames already in the bounded queue
        // so Finish during a fast fling doesn't lose the last visible strip.
        stopReading(drain:true)
        previewTask?.cancel()
        wake()
    }
    private func complete(_ result:Result<CGImage?,Error>) {
        guard let callback = done else { return }
        done = nil
        wake()
        stopReading()
        previewTask?.cancel(); previewTask = nil
        observers.forEach { $0.0.removeObserver($0.1) }; observers.removeAll()
        hud?.close(); hud = nil; task = nil
        callback(result)
    }
}
