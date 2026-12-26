import SwiftUI
import UniformTypeIdentifiers

@MainActor final class FloatPresenter {
    private var panel: NSPanel?
    private var timeout: Task<Void,Never>?
    private var lifetime = 0
    func hide() {
        timeout?.cancel(); timeout = nil
        panel?.orderOut(nil); panel?.contentView = nil; panel = nil
    }
    func present<V:View>(_ content:V, at screen:NSScreen?, duration:Int, toast:Bool = false) {
        hide()
        guard let screen = screen ?? NSScreen.main else { return }
        let host = NSHostingView(rootView:content)
        let frame = screen.visibleFrame.insetBy(dx:18,dy:18)
        let size = host.fittingSize
        let index = UserDefaults.standard.integer(forKey:"corner")
        let x = toast ? frame.midX-size.width/2 : (index % 2 == 0 ? frame.maxX-size.width : frame.minX)
        let y = toast || index < 2 ? frame.minY : frame.maxY-size.height
        let win = NSPanel(contentRect:NSRect(origin:NSPoint(x:x,y:y),size:size),
                          styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        win.contentView = host; win.hidesOnDeactivate = false; win.isReleasedWhenClosed = false
        win.isOpaque = false; win.backgroundColor = .clear; win.hasShadow = true
        win.isMovableByWindowBackground = !toast; win.ignoresMouseEvents = toast
        win.level = .statusBar; win.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        win.orderFrontRegardless()
        panel = win; lifetime = duration; hover(false)
    }
    func hover(_ inside:Bool) {
        timeout?.cancel()
        if inside || lifetime == 0 { return }
        timeout = Task { [weak self, lifetime] in
            try? await Task.sleep(for:.seconds(lifetime))
            if !Task.isCancelled { self?.hide() }
        }
    }
}

struct FlashNotice: View {
    let text: String
    let icon: String
    var body: some View {
        HStack(spacing:9) {
            Image(systemName:icon).foregroundStyle(Color.snap)
            Text(text).font(.system(size:13,weight:.medium)).lineLimit(3).frame(maxWidth:460)
        }.padding(.horizontal,17).padding(.vertical,11).background(.thickMaterial,in:Capsule()).fixedSize()
    }
}

// Offer the untouched gain-map container to consumers that accept HEIC.
private struct SharedScreenshot: Transferable {
    let shot: Shot
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType:.heic) { $0.shot.original }
            .suggestedFileName { _ in Images.name("heic") }
            .exportingCondition { $0.shot.isHDR }
        DataRepresentation(exportedContentType:.png) { try $0.shot.compatiblePNG() }
            .suggestedFileName { _ in Images.name("png") }
    }
}

struct PreviewCard: View {
    let app: SnapApp
    let shot: Shot
    let copied: Bool
    @AppStorage(L10n.key) private var language = AppLanguage.system.rawValue
    func use(_ block:(CGImage)->Void) {
        if let image = Images.read(shot.original) { app.quick.hide(); block(image) }
    }
    var body: some View {
        VStack(spacing:8) {
            HStack(spacing:6) {
                Image(systemName:"viewfinder").foregroundStyle(Color.snap)
                Text(copied ? L("已复制", "Copied") : L("截图预览", "Preview")).font(.system(size:12,weight:.medium))
                Spacer()
                Text(shot.size).font(.system(size:11,design:.rounded)).monospacedDigit().foregroundStyle(.secondary)
                Button { app.quick.hide() } label: {
                    Image(systemName:"xmark.circle.fill").font(.system(size:15)).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help(L("关闭", "Close")).accessibilityLabel(L("关闭", "Close"))
            }.padding(.horizontal,3)
            Image(decorative:shot.small,scale:1).resizable().interpolation(.high).scaledToFit()
                .frame(width:268,height:142)
                .background(.black.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                .clipShape(RoundedRectangle(cornerRadius:10))
                .contentShape(Rectangle()).onTapGesture { use(app.edit) }
                .onDrag {
                    let provider = NSItemProvider()
                    let item = shot
                    provider.registerDataRepresentation(forTypeIdentifier:item.type.identifier,visibility:.all) { done in
                        done(item.original,nil); return nil
                    }
                    if item.isHDR {
                        provider.registerDataRepresentation(forTypeIdentifier:UTType.png.identifier,visibility:.all) { done in
                            Task.detached {
                                do { done(try item.compatiblePNG(),nil) } catch { done(nil,error) }
                            }
                            return nil
                        }
                    }
                    provider.suggestedName = Images.name(item.suffix)
                    return provider
                }.help(L("点按标注，或拖到其他应用", "Click to annotate or drag to another app."))
            HStack(spacing:0) {
                IconAction("square.and.pencil",L("标注", "Annotate")) { use(app.edit) }
                Spacer()
                IconAction("text.viewfinder",L("识别与校对", "Recognize and Review Text")) { use(app.review) }
                Spacer()
                IconAction("person.and.background.dotted",L("抠图","Cutout")) { use(app.cutout) }
                Spacer()
                IconAction("pin",L("置顶", "Pin")) { use { app.pin($0,source:shot.isHDR ? shot : nil) } }
                Spacer()
                IconAction("square.and.arrow.down",L("另存为", "Save As")) { app.quick.hide(); app.saveShot(shot) }
                Spacer()
                ShareLink(item: SharedScreenshot(shot:shot),
                          preview:SharePreview("Snaplet",image:Image(decorative:shot.small,scale:1))) {
                    Image(systemName:"square.and.arrow.up").font(.system(size:14,weight:.medium)).frame(width:30,height:29)
                }.buttonStyle(HoverButton()).help(L("通过系统分享", "Share")).accessibilityLabel(L("通过系统分享", "Share"))
                Spacer()
                Button {
                    app.copyShot(shot)
                    app.quick.hide()
                } label: {
                    Text(L("复制", "Copy")).font(.system(size:12,weight:.semibold)).frame(width:51,height:27)
                        .foregroundStyle(.white).background(Color(red:0,green:0.48,blue:0.42),in:Capsule())
                }.buttonStyle(.plain)
            }.padding(.horizontal,5).padding(.vertical,4).snapControlSurface(radius:19)
        }.padding(11).frame(width:298).background(.regularMaterial,in:RoundedRectangle(cornerRadius:23))
            .overlay(RoundedRectangle(cornerRadius:23).strokeBorder(.primary.opacity(0.1)))
            .id(language)
            .onHover { app.quick.hover($0) }
            .gesture(DragGesture(minimumDistance:60).onEnded { g in if abs(g.translation.width)>80 { app.quick.hide() } })
    }
}

@MainActor final class PinWindow: NSPanel,NSWindowDelegate {
    private let original: CGImage
    private let source: Shot?
    private weak var ownerApp: SnapApp?
    private let dismiss: ()->Void
    private let aspect: CGFloat
    private let natural: CGFloat
    override var canBecomeKey: Bool { true }

    init(_ image:CGImage, app: SnapApp, screen: NSScreen, source: Shot? = nil, close:@escaping ()->Void) {
        self.source = source
        self.original = image; self.ownerApp = app; self.dismiss = close
        aspect = CGFloat(image.width)/CGFloat(image.height)
        natural = CGFloat(image.width)/screen.backingScaleFactor
        let bounds = screen.visibleFrame
        let w = min(max(100,natural),bounds.width*0.62,bounds.height*0.70*aspect)
        let rect = NSRect(x:bounds.midX-w/2,y:bounds.midY-w/aspect/2,width:w,height:w/aspect)
        super.init(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel,.resizable],backing:.buffered,defer:false)
        delegate = self
        isReleasedWhenClosed = false; isOpaque = false; hasShadow = true; backgroundColor = .clear
        level = .floating; hidesOnDeactivate = false; isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        contentAspectRatio = CGSize(width:image.width,height:image.height)
        minSize = NSSize(width:min(70,w),height:min(50,w/aspect))
        let pic = PinSurface(frame:NSRect(origin:.zero,size:rect.size))
        pic.image = NSImage(cgImage:image,size:NSSize(width:image.width,height:image.height))
        pic.imageScaling = .scaleProportionallyUpOrDown
        pic.wantsLayer = true; pic.layer?.cornerRadius = 5; pic.layer?.masksToBounds = true
        pic.layer?.borderColor = NSColor.gray.withAlphaComponent(0.3).cgColor; pic.layer?.borderWidth = 1
        contentView = pic
        updateLanguage()
        NotificationCenter.default.addObserver(self,selector:#selector(languageDidChange(_:)),name:L10n.didChange,object:nil)
    }
    @objc private func languageDidChange(_ notification: Notification) { updateLanguage() }
    private func updateLanguage() {
        contentView?.toolTip = L("拖动移动 · 滚轮缩放 · 右键更多 · 双击关闭",
                                 "Drag to move · Scroll to zoom · Right-click for options · Double-click to close")
        contentView?.setAccessibilityLabel(L("置顶贴图", "Pinned Image"))
    }
    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self,name:L10n.didChange,object:nil)
        delegate = nil; dismiss()
    }
    func zoom(by factor:CGFloat) {
        guard let bounds = screen?.visibleFrame else { return }
        let newWidth = min(max(60,frame.width*factor),bounds.width,bounds.height*aspect)
        let newHeight = newWidth/aspect
        setFrame(NSRect(x:max(bounds.minX,min(frame.midX-newWidth/2,bounds.maxX-newWidth)),
                        y:max(bounds.minY,min(frame.midY-newHeight/2,bounds.maxY-newHeight)),
                        width:newWidth,height:newHeight),display:true)
    }
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 53 { close(); return }
        if let vector = [123:NSPoint(x:-1,y:0),124:NSPoint(x:1,y:0),125:NSPoint(x:0,y:-1),126:NSPoint(x:0,y:1)][Int(event.keyCode)] {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            setFrameOrigin(NSPoint(x:frame.minX+vector.x*step,y:frame.minY+vector.y*step)); return
        }
        super.keyDown(with:event)
    }
    private func copyOriginal() {
        if let source { ownerApp?.copyShot(source) } else { ownerApp?.copyImage(original) }
    }
    private func saveOriginal() {
        if let source { ownerApp?.saveShot(source) } else { ownerApp?.save(original) }
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.keyCode {
            case 8: copyOriginal(); return true
            case 1: saveOriginal(); return true
            case 13: close(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with:event)
    }
    func popup(_ event:NSEvent) {
        let menu = NSMenu()
        let choices = [L("复制图片", "Copy Image"),L("另存为…", "Save As…"),L("标注", "Annotate"),
                       L("识别文字", "Recognize Text"),L("按实际大小显示", "Actual Size"),
                       L("不透明度 100%", "100% Opacity"),L("不透明度 75%", "75% Opacity"),
                       L("不透明度 50%", "50% Opacity"),L("鼠标穿透", "Enable Click-Through"),
                       L("关闭贴图", "Close Pinned Image")]
        for (tag,label) in choices.enumerated() {
            if tag == 4 {
                let cutout = menu.addItem(withTitle:L("抠图","Cutout"),action:#selector(choose(_:)),keyEquivalent:"")
                cutout.tag = 10; cutout.target = self
            }
            if [4,5,8,9].contains(tag) { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle:label,action:#selector(choose(_:)),keyEquivalent:"")
            item.tag = tag; item.target = self
            if (5...7).contains(tag) && abs(alphaValue - (1-CGFloat(tag-5)*0.25))<0.01 { item.state = .on }
        }
        if let view = contentView { NSMenu.popUpContextMenu(menu,with:event,for:view) }
    }
    @objc private func choose(_ item:NSMenuItem) {
        switch item.tag {
        case 0:copyOriginal()
        case 1:saveOriginal()
        case 2:ownerApp?.edit(original)
        case 3:ownerApp?.review(original)
        case 10:ownerApp?.cutout(original)
        case 4:zoom(by:natural/max(1,frame.width))
        case 5...7:alphaValue = 1-CGFloat(item.tag-5)*0.25
        case 8:
            ignoresMouseEvents = true
            ownerApp?.notice(L("在菜单栏的「更多工具」中取消穿透", "To turn off click-through, choose More Tools → Unlock Pins."),icon:"pin")
        default:close()
        }
    }
}

private final class PinSurface:NSImageView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func rightMouseDown(with event:NSEvent) { (window as? PinWindow)?.popup(event) }
    override func mouseDown(with event:NSEvent) {
        if event.clickCount == 2 { window?.close() }
        else if event.modifierFlags.contains(.control) { rightMouseDown(with:event) }
        else { window?.makeKey(); window?.performDrag(with:event) }
    }
    override func scrollWheel(with event:NSEvent) {
        (window as? PinWindow)?.zoom(by:pow(1.03,min(6,max(-6,event.scrollingDeltaY))))
    }
    override func magnify(with event:NSEvent) { (window as? PinWindow)?.zoom(by:1+event.magnification) }
}
