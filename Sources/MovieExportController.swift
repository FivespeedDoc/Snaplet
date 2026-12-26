import AVKit
import SwiftUI
import UniformTypeIdentifiers

// Only the clock and the timeline cursor need the player's 20 Hz updates.
@MainActor fileprivate final class MoviePlayhead: ObservableObject {
    @Published var position: Double = 0
}

private struct PlayheadView<Content: View>: View {
    @ObservedObject var playhead: MoviePlayhead
    let content: (Double) -> Content
    var body: some View { content(playhead.position) }
}

@MainActor final class MovieExportController: NSObject, ObservableObject, NSWindowDelegate {
    private let source: URL
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 770, height: 612),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private var onClose: (() -> Void)?
    private var loadTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var observer: Any?
    private var playerStatus: NSKeyValueObservation?
    private var finishedObserver: NSObjectProtocol?
    private var lastSave: (trim: MovieTrim?, gif: Bool, hevc:Bool)?
    fileprivate let player = AVPlayer()
    fileprivate let playhead = MoviePlayhead()
    @Published fileprivate var locale = L10n.locale
    @Published fileprivate var range: MovieTrim?
    @Published fileprivate var frames = [NSImage]()
    @Published fileprivate var playing = false
    @Published fileprivate var muted = false
    @Published fileprivate var hasAudio = false
    @Published fileprivate var gif: Bool
    @Published fileprivate var preferHEVC: Bool
    @Published fileprivate var sourceHEVC: Bool?
    fileprivate var formatCode: String {
        get { gif ? "gif" : preferHEVC ? "hevc" : "h264" }
        set {
            if newValue != "gif" { preferHEVC = newValue == "hevc" }
            setFormat(newValue == "gif")
        }
    }
    @Published fileprivate var loading = true
    @Published fileprivate var previewUnavailable = false
    @Published fileprivate var progress: Double?
    @Published fileprivate var note: Note?

    fileprivate enum Note {
        case exported(String), canceled

        var text: String {
            switch self {
            case .exported(let name): return L("已导出 \(name)", "Exported \(name)")
            case .canceled: return L("已取消导出，原片仍可编辑。", "Export canceled. You can keep editing.")
            }
        }
    }

    init(url: URL, preferGIF: Bool, preferHEVC: Bool = true, onClose: @escaping () -> Void) {
        source = url
        gif = preferGIF
        self.preferHEVC = preferHEVC
        self.onClose = onClose
        super.init()
        updateTitle()
        NotificationCenter.default.addObserver(self, selector: #selector(languageDidChange(_:)), name: L10n.didChange, object: nil)
        window.titlebarAppearsTransparent = true
        window.contentMinSize = NSSize(width: 640, height: 475)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    private func updateTitle() { window.title = L("录屏预览与裁剪", "Preview and Trim Recording") }

    @objc private func languageDidChange(_ notification: Notification) {
        updateTitle()
        locale = L10n.locale
    }

    var needsConfirmation: Bool {
        guard onClose != nil else { return false }
        guard let lastSave else { return true }
        return exportTask != nil || range != lastSave.trim || gif != lastSave.gif || (!gif && preferHEVC != lastSave.hevc)
    }

    func show() {
        guard onClose != nil else { return }
        if loadTask == nil {
            window.contentView = NSHostingView(rootView: MovieReview(model: self))
            window.center()
            loadTask = Task { [weak self] in await self?.prepare() }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func requestClose() { window.performClose(nil) }

    private func prepare() async {
        let asset = AVURLAsset(url: source)
        guard let duration = try? await asset.load(.duration),
              let trim = MovieTrim(duration: duration.seconds) else {
            loading = false
            gif = false
            return
        }
        sourceHEVC = await MovieExporter.isHEVC(asset)
        let audio = try? await asset.loadTracks(withMediaType: .audio)
        guard !Task.isCancelled else { return }
        hasAudio = !(audio?.isEmpty ?? true)
        let item = AVPlayerItem(asset: asset)
        playerStatus = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                self?.pause()
                self?.previewUnavailable = true
            }
        }
        player.replaceCurrentItem(with: item)
        player.isMuted = gif
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) {
            [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.playing, time.seconds.isFinite else { return }
                self.playhead.position = time.seconds
            }
        }
        finishedObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                                   object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let range = self.range else { return }
                self.playing = false
                self.playhead.position = range.end
            }
        }
        range = trim
        loading = false
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 176, height: 100)
        for index in 0..<10 {
            let time = MovieTrim.time(trim.duration * (Double(index) + 0.5) / 10)
            guard !Task.isCancelled, let frame = try? await generator.image(at: time).image, !Task.isCancelled else { break }
            frames.append(NSImage(cgImage: frame, size: .zero))
        }
    }

    private func pause() {
        guard playing else { return }
        playing = false
        player.pause()
    }

    fileprivate func togglePlayback() {
        guard let range, !previewUnavailable, progress == nil else { return }
        if playing { pause(); return }
        if playhead.position < range.start || playhead.position >= range.end - 0.01 { seek(range.start) }
        player.currentItem?.forwardPlaybackEndTime = range.timeRange.end
        playing = true
        player.play()
    }

    fileprivate func setFormat(_ asGIF: Bool) {
        gif = asGIF
        player.isMuted = gif || muted
        note = nil
    }

    fileprivate func toggleMute() {
        muted.toggle()
        player.isMuted = gif || muted
    }

    fileprivate func seek(_ seconds: Double) {
        guard let range else { return }
        pause()
        playhead.position = min(range.end, max(range.start, seconds))
        let visible = min(playhead.position, max(range.start, range.end - 1.0 / 60))
        player.seek(to: MovieTrim.time(visible), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    fileprivate func adjust(start: Bool, to seconds: Double) {
        guard var next = range else { return }
        if start { next.setStart(seconds) } else { next.setEnd(seconds) }
        let edge = start ? next.start : next.end
        if next != range {
            range = next
            if note != nil { note = nil }
            player.currentItem?.forwardPlaybackEndTime = next.timeRange.end
        } else if !playing && edge == playhead.position { return }
        seek(edge)
    }

    fileprivate func reset() {
        guard let range else { return }
        self.range = MovieTrim(duration: range.duration)
        player.currentItem?.forwardPlaybackEndTime = .invalid
        note = nil
        seek(0)
    }

    fileprivate func chooseDestination() {
        guard exportTask == nil, window.attachedSheet == nil else { return }
        pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [gif ? .gif : .mpeg4Movie]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = L("导出", "Export")
        panel.nameFieldStringValue = Images.name(gif ? "gif" : "mp4")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.export(to: url)
        }
    }

    private func export(to url: URL) {
        let selected = range
        let asGIF = gif
        let hevc = preferHEVC
        note = nil
        progress = 0
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer { self.progress = nil; self.exportTask = nil }
            do {
                try await MovieExporter.write(self.source, to: url, trim: selected, gif: asGIF,
                                              locallyRecorded: true, preferHEVC: hevc) { [weak self] value in
                    guard let self, let previous = self.progress, value > previous else { return }
                    self.progress = value
                }
                self.lastSave = (selected, asGIF, hevc)
                self.note = .exported(url.lastPathComponent)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.note = .canceled
                } else {
                    let alert = NSAlert()
                    alert.messageText = L("导出失败", "Export Failed")
                    alert.informativeText = error.localizedDescription +
                        L("\n可重试，或重置范围后选择原始编码保存 MP4。", "\nTry again, or reset the range and select the original codec to save the MP4.")
                    alert.addButton(withTitle: L("好", "OK"))
                    _ = await alert.beginSheetModal(for: self.window)
                }
            }
        }
    }

    fileprivate func cancelExport() { exportTask?.cancel() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender.attachedSheet == nil else { return false }
        guard needsConfirmation else { return true }
        pause()
        let alert = NSAlert()
        if exportTask != nil {
            alert.messageText = L("正在导出录屏", "Export in Progress")
            alert.informativeText = L("停止导出后可以继续调整片段。", "You can continue editing the clip after stopping the export.")
            alert.addButton(withTitle: L("继续导出", "Keep Exporting"))
            alert.addButton(withTitle: L("停止导出", "Stop Export"))
            if alert.runModal() == .alertSecondButtonReturn { cancelExport() }
            return false
        }
        alert.messageText = L("放弃未导出的录屏？", "Discard this recording?")
        alert.informativeText = L("关闭后将删除临时原片。已导出的文件会保留。",
                                  "Closing deletes the temporary recording. Files you’ve already exported will be kept.")
        alert.addButton(withTitle: L("继续编辑", "Keep Editing"))
        alert.addButton(withTitle: L("放弃并关闭", "Discard and Close")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: L10n.didChange, object: nil)
        loadTask?.cancel()
        pause()
        playerStatus?.invalidate()
        if let observer { player.removeTimeObserver(observer) }
        if let finishedObserver { NotificationCenter.default.removeObserver(finishedObserver) }
        player.replaceCurrentItem(with: nil)
        window.contentView = nil
        let callback = onClose
        onClose = nil
        callback?()
    }
}

private struct MoviePlaybackView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.allowsVideoFrameAnalysis = false
        view.showsSharingServiceButton = false
        return view
    }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}

private struct MovieReview: View {
    @ObservedObject var model: MovieExportController

    var body: some View {
        VStack(spacing: 14) {
            Group {
                if model.loading {
                    ProgressView(L("读取录屏…", "Loading recording…")).controlSize(.small)
                } else if let range = model.range {
                    if model.previewUnavailable {
                        ContentUnavailableView(L("暂时无法播放", "Playback Unavailable"), systemImage: "film",
                            description: Text(L("重置范围后可以保存原始 MP4。", "Reset the range to save the original MP4.")))
                    } else {
                        MoviePlaybackView(player: model.player)
                            .background(.black).clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay { Color.clear.contentShape(Rectangle()).onTapGesture { model.togglePlayback() } }
                    }
                    controls(range)
                    MovieTimeline(model: model, range: range)
                    trimControls(range)
                } else {
                    ContentUnavailableView(L("暂时无法预览", "Preview Unavailable"), systemImage: "film",
                        description: Text(L("可以将原始录屏保存为 MP4。", "You can save the original recording as an MP4.")))
                }
            }
            .disabled(model.progress != nil)
            Divider()
            footer
        }
        .padding(.horizontal, 20).padding(.bottom, 18).padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Color.snap)
        .environment(\.locale, model.locale)
        .onKeyPress(keys: ["w"], phases: .down) { event in
            guard event.modifiers == .command else { return .ignored }
            model.requestClose()
            return .handled
        }
    }

    private func controls(_ range: MovieTrim) -> some View {
        HStack(spacing: 11) {
            Button(action: model.togglePlayback) {
                Image(systemName: model.playing ? "pause.fill" : "play.fill")
                    .frame(width: 21, height: 22).foregroundStyle(Color.snap)
            }.buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                .help(model.playing ? L("暂停（空格）", "Pause (Space)") : L("播放选中片段（空格）", "Play Selection (Space)"))
                .accessibilityLabel(model.playing ? L("暂停", "Pause") : L("播放选中片段", "Play Selection"))
                .disabled(model.previewUnavailable)
            PlayheadView(playhead: model.playhead) { position in
                Text(MovieTrim.clock(position)).monospacedDigit()
            }
            Text("/  " + MovieTrim.clock(range.duration)).monospacedDigit().foregroundStyle(.secondary)
            if model.hasAudio {
                Button(action: model.toggleMute) {
                    Image(systemName: model.gif || model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }.buttonStyle(.plain).disabled(model.gif).help(L("切换预览声音", "Toggle Preview Sound"))
                    .accessibilityLabel(model.gif || model.muted ? L("取消预览静音", "Unmute Preview") : L("预览静音", "Mute Preview"))
            }
            Spacer()
            Label(L("已选 ", "Selected ") + MovieTrim.clock(range.length), systemImage: "scissors")
                .monospacedDigit().foregroundStyle(Color.snap).fontWeight(.semibold)
        }
    }

    private func trimControls(_ range: MovieTrim) -> some View {
        HStack(spacing: 20) {
            ForEach([true, false], id: \.self) { start in
                let edge = start ? range.start : range.end
                Stepper {
                    Text(start ? L("开始", "Start") : L("结束", "End")).foregroundStyle(.secondary)
                    Text(MovieTrim.clock(edge)).monospacedDigit()
                } onIncrement: { model.adjust(start: start, to: edge + 0.1) }
                  onDecrement: { model.adjust(start: start, to: edge - 0.1) }
                    .fixedSize()
            }
            Spacer()
            Button(L("重置范围", "Reset Range"), systemImage: "arrow.counterclockwise", action: model.reset)
                .buttonStyle(.plain).disabled(range.isWhole)
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 14) {
            if let progress = model.progress {
                Text(progress >= 0.99 ? L("正在保存…", "Saving…") : L("正在导出…", "Exporting…"))
                ProgressView(value: progress)
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                Button(L("取消导出", "Cancel Export"), action: model.cancelExport).disabled(progress >= 0.99)
            } else {
                if model.range != nil {
                    Picker(L("格式", "Format"), selection: $model.formatCode) {
                        Text("H.265").tag("hevc")
                        Text("H.264").tag("h264")
                        Text("GIF").tag("gif")
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 192)
                }
                Group {
                    if let note = model.note {
                        Text(note.text).help(note.text)
                    } else if model.gif, let range = model.range {
                        let plan = MovieGIFPlan(range)
                        Text(plan.summary)
                    } else if let range = model.range {
                        if range.isWhole, let original = model.sourceHEVC, original != model.preferHEVC {
                            Text(original ? L("H.265 转 H.264","H.265 → H.264") : L("H.264 转 H.265","H.264 → H.265"))
                        } else {
                            Text(range.isWhole ? L("保留原片画质", "Original quality") : L("仅导出选中片段", "Selection only"))
                        }
                    }
                }.font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.9)
                Spacer()
                Button(model.gif ? L("导出 GIF…", "Export GIF…") : L("导出 MP4…", "Export MP4…"), systemImage: "square.and.arrow.down",
                       action: model.chooseDestination)
                    .snapGlassAction(prominent: true).controlSize(.large).fixedSize().disabled(model.loading)
                    .keyboardShortcut("s", modifiers: .command)
            }
        }.frame(minHeight: 33)
    }
}

private struct MovieTimeline: View {
    @ObservedObject var model: MovieExportController
    let range: MovieTrim
    private enum DragTarget { case start, end, playhead }
    @ViewState private var dragging: DragTarget?
    @ViewState private var origin: Double = 0

    var body: some View {
        GeometryReader { proxy in
            let grip: CGFloat = 15
            let width = max(1, proxy.size.width - grip * 2)
            let left = width * range.start / range.duration
            let right = width * range.end / range.duration
            let height = proxy.size.height
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { index in
                        Color.gray.opacity(0.3)
                            .overlay {
                                if index < model.frames.count {
                                    Image(nsImage: model.frames[index]).resizable().scaledToFill()
                                }
                            }.clipped()
                    }
                }.frame(width: width).offset(x: grip)
                Color.black.opacity(0.58).frame(width: left).offset(x: grip)
                Color.black.opacity(0.58).frame(width: max(0, width - right)).offset(x: grip + right)
                RoundedRectangle(cornerRadius: 7).strokeBorder(Color.snap, lineWidth: 3)
                    .frame(width: right - left + grip * 2).offset(x: left)
                handle("chevron.compact.right", width: grip).offset(x: left)
                handle("chevron.compact.left", width: grip).offset(x: right + grip)
                PlayheadView(playhead: model.playhead) { position in
                    Capsule().fill(.white).frame(width: 2, height: height + 5).shadow(color: .black, radius: 2)
                        .offset(x: grip + width * position / range.duration - 1)
                }
            }
            .frame(width: proxy.size.width, height: height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                if dragging == nil {
                    let x = value.startLocation.x
                    let a = abs(x - left - grip / 2)
                    let b = abs(x - right - grip * 1.5)
                    dragging = min(a, b) > 14 ? .playhead : (a < b ? .start : .end)
                    origin = dragging == .start ? range.start : range.end
                }
                switch dragging {
                case .start, .end:
                    model.adjust(start: dragging == .start, to: origin + value.translation.width / width * range.duration)
                default: model.seek((value.location.x - grip) / width * range.duration)
                }
            }.onEnded { _ in dragging = nil })
        }
        .frame(height: 54)
        .help(L("拖动两端调整导出范围，拖动中间查看画面", "Drag the ends to trim. Drag in the middle to preview."))
    }

    private func handle(_ symbol: String, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(Color.snap).frame(width: width)
            .overlay { Image(systemName: symbol).foregroundStyle(Color(nsColor: .windowBackgroundColor)).fontWeight(.bold) }
    }
}
