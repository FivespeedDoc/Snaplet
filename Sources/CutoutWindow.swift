import SwiftUI
import UniformTypeIdentifiers

@MainActor final class CutoutWindow: NSObject, ObservableObject, NSWindowDelegate {
    let image: CGImage
    private let engine: CutoutEngine
    private weak var app: SnapApp?
    private let onClose: () -> Void
    private lazy var window = NSWindow(contentRect:NSRect(x:0,y:0,width:770,height:548),
                                  styleMask:[.titled,.closable,.miniaturizable,.resizable],
                                  backing:.buffered,defer:false)
    private var processing: Task<Void,Never>?
    private var picking: Task<Void,Never>?
    private var exporting: Task<Void,Never>?
    @Published private(set) var subjects = IndexSet()
    @Published private(set) var selection = IndexSet()
    @Published private var result: CutoutEngine.Selection?
    @Published private(set) var draft: CutoutEngine.Selection?
    @Published private(set) var busy = true
    @Published private(set) var writing = false
    @Published private(set) var failure: String?
    @Published var original = false
    @Published var cropped = true
    // Only full-resolution results can reach drag, pin, edit, save and copy.
    var output: CGImage? { result?.output(cropped: cropped) }
    init(image: CGImage, app: SnapApp, onClose: @escaping () -> Void) {
        self.app = app
        self.image = image
        engine = CutoutEngine(image:image)
        self.onClose = onClose
        super.init()
    }

    @objc private func updateTitle() { window.title = L("抠图","Cutout") }
    func show() {
        // Run Vision in parallel with creating the AppKit window and SwiftUI hierarchy.
        analyze()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width:620,height:384)
        window.contentView = NSHostingView(rootView:CutoutView(model:self))
        updateTitle()
        NotificationCenter.default.addObserver(self,selector:#selector(updateTitle),name:L10n.didChange,object:nil)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        processing?.cancel()
        picking?.cancel()
        // A confirmed file save owns its image until the atomic write completes.
        NotificationCenter.default.removeObserver(self)
        window.delegate = nil
        window.contentView = nil
        onClose()
    }
    func analyze() { render(nil) }
    private func render(_ ids: IndexSet?) {
        processing?.cancel()
        failure = nil
        result = nil
        draft = nil
        busy = true
        processing = Task.detached(priority: .userInitiated) { [weak self, engine] in
            do {
                let selected: IndexSet
                if let ids {
                    selected = ids
                } else {
                    selected = try await engine.analyze()
                }
                // For smaller images the final result is ready in a single pass.
                // Publish once, without an intermediate layout or extra child task.
                if !engine.usesPreview {
                    let final = try await engine.renderSelection(selected)
                    await self?.finish(.success(final), subjects: ids == nil ? selected : nil)
                    return
                }
                let preview = await engine.preview(selected)
                // Refinement can proceed even if AppKit is still opening the window.
                async let cut = engine.renderSelection(selected)
                await self?.showDraft(preview, subjects: ids == nil ? selected : nil)
                let final = try await cut
                await self?.finish(.success(final))
            } catch {
                await self?.finish(.failure(error))
            }
        }
    }
    private func showDraft(_ preview: CutoutEngine.Selection?, subjects ids: IndexSet?) {
        guard !Task.isCancelled else { return }
        if let ids {
            subjects = ids
            selection = ids
        }
        draft = preview
    }
    private func finish(_ outcome: Result<CutoutEngine.Selection, Error>, subjects ids: IndexSet? = nil) {
        guard !Task.isCancelled else { return }
        if let ids {
            subjects = ids
            selection = ids
        }
        switch outcome {
        case .success(let cut): result = cut
        case .failure(let error): failure = error.localizedDescription
        }
        draft = nil
        busy = false
    }
    func select(_ ids:IndexSet) {
        guard !ids.isEmpty, ids.isSubset(of:subjects) else { return }
        original = false
        guard selection != ids else { return }
        selection = ids
        render(ids)
    }
    func toggle(_ id:Int) {
        var ids = selection
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        select(ids)
    }
    func pick(at point:CGPoint, extending:Bool) {
        picking?.cancel()
        picking = Task { [weak self,engine] in
            guard let id = await engine.instance(at:point), !Task.isCancelled, let self else { return }
            if extending { self.toggle(id) } else { self.select(IndexSet(integer:id)) }
        }
    }
    func pin() { if let output { app?.pin(output) } }
    func edit() { if let output { app?.edit(output) } }
    func save() {
        guard !writing, output != nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = Images.name("png")
        panel.canCreateDirectories = true
        panel.beginSheetModal(for:window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.export(to:url)
        }
    }
    func copy() { export(to:nil) }
    private func export(to url:URL?) {
        guard let output, !writing else { return }
        writing = true
        let change = NSPasteboard.general.changeCount
        exporting = Task { [weak self, weak app] in
            defer { self?.writing = false }
            do {
                let data = try await Task.detached(priority:.userInitiated) { () -> Data? in
                    let bytes = try Images.data(output,format:.png)
                    if let url {
                        try bytes.write(to:url,options:.atomic)
                        return nil
                    }
                    return bytes
                }.value
                if let data {
                    guard self != nil else { return }
                    guard NSPasteboard.general.changeCount == change else {
                        throw SnapError(L("剪贴板内容已改变，请再次复制。","The clipboard changed. Copy the cutout again."))
                    }
                    app?.copyPNG(data)
                } else if let url { app?.notice(L("已保存 ","Saved ")+url.lastPathComponent) }
            } catch { app?.problem(error) }
        }
    }
}

private struct CutoutView: View {
    @ObservedObject var model: CutoutWindow
    @AppStorage(L10n.key) private var language = AppLanguage.system.rawValue
    @ViewState private var backdrop = 0
    @Environment(\.colorScheme) private var scheme
    private var subjectName: String {
        if model.selection == model.subjects { return L("全部主体","All Subjects") }
        if model.selection.count == 1, let id = model.selection.first { return L("主体 \(id)","Subject \(id)") }
        let count = model.selection.count
        return L("已选 \(count) 个","\(count) Selected")
    }
    private var top: some View {
        HStack(spacing:14) {
            Picker(L("预览","Preview"),selection:$model.original) {
                Text(L("原图","Original")).tag(true)
                Text(L("抠图","Cutout")).tag(false)
            }.pickerStyle(.segmented).labelsHidden().frame(width:165).disabled(model.subjects.isEmpty)
            if model.subjects.count > 1 {
                Menu {
                    Button(L("全部主体","All Subjects")) { model.select(model.subjects) }
                    Divider()
                    ForEach(Array(model.subjects),id:\.self) { id in
                        Toggle(L("主体 \(id)","Subject \(id)"),isOn:Binding(
                            get:{ model.selection.contains(id) },set:{ _ in model.toggle(id) }))
                            .disabled(model.selection.count == 1 && model.selection.contains(id))
                    }
                } label: { Label(subjectName,systemImage:"person.and.background.dotted") }
                    .fixedSize()
            }
            Spacer()
            Toggle(L("裁去空白","Trim Edges"),isOn:$model.cropped).toggleStyle(.checkbox)
                .help(L("关闭后保留原图尺寸","Turn off to keep the original canvas size"))
                .disabled(model.subjects.isEmpty)
            Picker(L("预览背景","Preview Background"),selection:$backdrop) {
                Image(systemName:"rectangle.checkered").accessibilityLabel(L("透明","Transparent")).tag(0)
                Image(systemName:"sun.max").accessibilityLabel(L("白色","White")).tag(1)
                Image(systemName:"moon.fill").accessibilityLabel(L("黑色","Black")).tag(2)
            }.labelsHidden().pickerStyle(.segmented).frame(width:108)
                .help(L("只改变预览背景，PNG 始终透明","Changes the preview only. PNG stays transparent."))
        }
        .padding(.horizontal,18).padding(.vertical,12)
    }
    @ViewBuilder private var background: some View {
        if backdrop != 0 { (backdrop == 1 ? Color.white : Color.black) }
        else {
            let dark = scheme == .dark
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin:.zero,size:size)),with:.color(Color(white:dark ? 0.16 : 0.92)))
                var squares = Path()
                for row in 0..<Int(ceil(size.height/14)) {
                    for col in stride(from:row % 2,to:Int(ceil(size.width/14)),by:2) {
                        squares.addRect(CGRect(x:col*14,y:row*14,width:14,height:14))
                    }
                }
                ctx.fill(squares,with:.color(Color(white:dark ? 0.205 : 0.975)))
            }.accessibilityHidden(true)
        }
    }
    private func preview(_ image:CGImage, pixelAspect:CGFloat = 1) -> some View {
        GeometryReader { proxy in
            let w = CGFloat(image.width) * pixelAspect, h = CGFloat(image.height)
            let ratio = min(proxy.size.width / w,proxy.size.height / h)
            let size = CGSize(width:w*ratio,height:h*ratio)
            let photo = Image(decorative:image,scale:1).resizable().interpolation(.high)
                .frame(width:size.width,height:size.height)
                .contentShape(Rectangle())
            Group {
                if model.original {
                    photo.onTapGesture(coordinateSpace:.local) { point in
                        guard size.width > 0, size.height > 0 else { return }
                        model.pick(at:CGPoint(x:point.x/size.width,y:point.y/size.height),
                                   extending:NSEvent.modifierFlags.contains(.shift))
                    }.accessibilityLabel(L("原图，点选要保留的主体","Original. Click a subject to keep it."))
                } else if let output = model.output {
                    photo.onDrag {
                        let provider = NSItemProvider()
                        provider.suggestedName = Images.name("png")
                        provider.registerDataRepresentation(forTypeIdentifier:UTType.png.identifier, visibility:.all) { send in
                            Task.detached(priority:.userInitiated) {
                                do { send(try Images.data(output),nil) }
                                catch { send(nil,error) }
                            }
                            return nil
                        }
                        return provider
                    }.accessibilityLabel(L("抠图，可拖出透明 PNG","Cutout. Drag to export a transparent PNG."))
                } else {
                    photo
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    private var controls: some View {
        HStack(spacing:10) {
            HStack(spacing:5) {
                IconAction("pin",L("置顶","Pin")) { model.pin() }
                IconAction("square.and.pencil",L("标注","Annotate")) { model.edit() }
            }.padding(.horizontal,9).frame(height:40).snapControlSurface(radius:20)
            Button(L("保存 PNG…","Save PNG…"),systemImage:"square.and.arrow.down") { model.save() }
                .snapGlassAction().keyboardShortcut("s",modifiers:.command)
            Button(L("复制","Copy"),systemImage:"doc.on.doc") { model.copy() }
                .snapGlassAction(prominent:true).keyboardShortcut("c",modifiers:.command)
        }.controlSize(.large).snapGlassGroup()
            .disabled(model.writing || model.output == nil)
    }
    var body: some View {
        VStack(spacing:0) {
            top.disabled(model.writing)
            ZStack {
                background
                Group {
                    if model.original { preview(model.image) }
                    else if let output = model.output { preview(output) }
                    else if let draft = model.draft {
                        preview(draft.output(cropped:model.cropped),pixelAspect:draft.pixelAspect)
                    } else if model.busy { preview(model.image) }
                }.padding(.horizontal,24).padding(.top,20).padding(.bottom,74)
                if let message = model.failure {
                    VStack(spacing:12) {
                        Image(systemName:"person.and.background.dotted").font(.largeTitle)
                        Text(message).multilineTextAlignment(.center).frame(maxWidth:350)
                        Button(L("重试","Retry")) { model.analyze() }
                    }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                }
            }.clipped().overlay(alignment:.bottom) {
                if model.output != nil && !model.original { controls.padding(.bottom,16) }
                if model.original {
                    Text(L("点按主体即可抠图，按住 ⇧ 点按可增减选择","Click a subject to isolate it. Shift-click to change the selection."))
                        .font(.callout).padding(.horizontal,15).padding(.vertical,9)
                        .background(.regularMaterial,in:Capsule()).padding(.bottom,16)
                } else if model.busy {
                    HStack(spacing:10) {
                        ProgressView().controlSize(.small)
                        Text(model.subjects.isEmpty ? L("正在识别主体…","Finding subjects…") : L("正在优化边缘…","Refining edges…"))
                    }.font(.callout).padding(.horizontal,15).padding(.vertical,9)
                        .background(.regularMaterial,in:Capsule()).padding(.bottom,16)
                }
            }
            HStack {
                if model.writing { ProgressView().controlSize(.mini); Text(L("正在导出…","Exporting…")) }
                else if model.busy && !model.original { Text(L("预览","Preview")) }
                else { Text(model.original ? L("原图","Original") : L("透明 PNG","Transparent PNG")) }
                Spacer()
                if let image = model.original ? model.image : model.output {
                    Text(verbatim:"\(image.width) × \(image.height) px").monospacedDigit()
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,18).frame(height:30)
        }
        .tint(.snap).environment(\.locale,L10n.locale).id(language)
    }
}
