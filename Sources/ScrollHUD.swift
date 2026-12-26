import SwiftUI

// A separate click-through window keeps the selection visible while the
// foreground application receives all clicks, wheel and trackpad events.
@MainActor private final class ScrollOutlinePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect:NSRect, to screen:NSScreen?) -> NSRect { frameRect }
}

@MainActor final class ScrollOutlineView: NSView {
    let hole: CGRect
    var warning = false {
        didSet { if oldValue != warning { needsDisplay = true } }
    }
    init(screen:CGRect, selection:CGRect) {
        hole = selection.offsetBy(dx:-screen.minX,dy:-screen.minY)
        super.init(frame:CGRect(origin:.zero,size:screen.size))
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect:NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !hole.isEmpty else { return }
        ctx.clear(dirtyRect)
        ctx.addRect(bounds)
        ctx.addRect(hole)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.16).cgColor)
        ctx.fillPath(using:.evenOdd)
        let color = warning ? NSColor.systemOrange : NSColor(srgbRed:0.03,green:0.87,blue:0.74,alpha:1)
        let outline = hole.insetBy(dx:-1.5,dy:-1.5).intersection(bounds.insetBy(dx:1.5,dy:1.5))
        let border = NSBezierPath(rect:outline)
        NSColor.black.withAlphaComponent(0.56).setStroke()
        border.lineWidth = 4; border.stroke()
        color.setStroke()
        border.lineWidth = 2.25; border.stroke()
        let ticks = NSBezierPath()
        let arm = min(16,outline.width / 3,outline.height / 3)
        for x in [outline.minX,outline.maxX] {
            for y in [outline.minY,outline.maxY] {
                ticks.move(to:CGPoint(x:x + (x == outline.minX ? arm : -arm),y:y))
                ticks.line(to:CGPoint(x:x,y:y))
                ticks.line(to:CGPoint(x:x,y:y + (y == outline.minY ? arm : -arm)))
            }
        }
        ticks.lineJoinStyle = .round; ticks.lineCapStyle = .round
        ticks.lineWidth = 4.5; ticks.stroke()
        NSColor.white.setStroke(); ticks.lineWidth = 1.5; ticks.stroke()
    }
}

@MainActor final class ScrollHUD {
    private let outline: ScrollOutlinePanel
    private let marker: ScrollOutlineView
    private let controls: NSPanel
    private let horizontal: Bool
    private var visible: CGRect
    private var placed = CGRect.null
    let selection: CGRect
    var windowIDs: Set<CGWindowID> { Set([outline,controls].map { CGWindowID($0.windowNumber) }) }
    var overlayVisible: Bool {
        outline.isVisible && outline.ignoresMouseEvents &&
        outline.convertToScreen(marker.convert(marker.hole,to:nil)) == selection
    }
    var controlsVisible: Bool {
        controls.isVisible && !controls.frame.isEmpty && controls.contentView?.bounds.isEmpty == false
    }

    init(session:ScrollSession, screen:NSScreen, rect:CGRect) {
        horizontal = session.horizontal
        selection = ScrollLayout.selection(rect,screen:screen.frame)
        visible = screen.visibleFrame
        marker = ScrollOutlineView(screen:screen.frame,selection:selection)
        outline = ScrollOutlinePanel(contentRect:screen.frame,styleMask:[.borderless,.nonactivatingPanel],
                                     backing:.buffered,defer:false)
        controls = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        for window in [outline,controls] {
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle,.stationary]
        }
        outline.ignoresMouseEvents = true
        outline.hasShadow = false
        outline.level = .floating
        outline.contentView = marker
        outline.setFrame(screen.frame,display:false)
        controls.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue + 1)
        controls.hasShadow = true
        controls.isMovableByWindowBackground = true
        controls.becomesKeyOnlyIfNeeded = true
        let host = NSHostingView(rootView:ScrollControls(session:session))
        host.sizingOptions = []
        controls.contentView = host
        resize(collapsed:false)
    }

    func show() {
        outline.orderFrontRegardless()
        controls.orderFrontRegardless()
    }
    func updateOutline(visible:Bool, warning:Bool) {
        marker.warning = warning
        if !visible { outline.orderOut(nil) }
        else if !outline.isVisible { outline.orderFrontRegardless() }
    }
    func resize(collapsed:Bool) {
        let size = collapsed ? CGSize(width:330,height:58) :
            (horizontal ? CGSize(width:372,height:232) : CGSize(width:234,height:374))
        let bounds = visible.insetBy(dx:8,dy:8)
        // Respect manual repositioning when switching to/from the compact bar.
        if !placed.isNull, controls.frame.origin != placed.origin, let active = controls.screen {
            let old = controls.frame
            let area = active.visibleFrame.insetBy(dx:8,dy:8)
            let x = old.midX > area.midX ? old.maxX-size.width : old.minX
            let y = old.midY > area.midY ? old.maxY-size.height : old.minY
            controls.setFrame(CGRect(x:max(area.minX,min(area.maxX-size.width,x)),
                                     y:max(area.minY,min(area.maxY-size.height,y)),
                                     width:min(size.width,area.width),height:min(size.height,area.height)),display:true)
            return
        }
        let next = ScrollLayout.place(selection:selection,visible:bounds,size:size,horizontal:horizontal)
        controls.setFrame(next,display:true)
        placed = controls.frame
    }
    func recoverControls() {
        guard let screen = controls.screen ?? NSScreen.main else { return }
        visible = screen.visibleFrame
        let bounds = visible.insetBy(dx:8,dy:8)
        if !bounds.contains(controls.frame) {
            let next = ScrollLayout.place(selection:.null,visible:bounds,size:controls.frame.size,horizontal:horizontal)
            controls.setFrame(next,display:true)
            placed = controls.frame
        }
    }
    func close() {
        for window in [outline,controls] {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}

private struct ScrollControls: View {
    @ObservedObject var session: ScrollSession
    private var detail: Bool { session.showingLatest }
    private var accent: Color { session.warning ? .orange : .teal }
    private var icon: String {
        if session.stopped { return "exclamationmark.triangle.fill" }
        if session.paused { return "pause.fill" }
        if session.warning { return "arrow.uturn.backward" }
        return session.horizontal ? "arrow.right" : "arrow.down"
    }

    private var headline: some View {
        HStack(spacing:8) {
            Image(systemName:icon).font(.system(size:13,weight:.bold)).foregroundStyle(accent)
                .frame(width:27,height:27).background(accent.opacity(0.13),in:Circle())
            VStack(alignment:.leading,spacing:2) {
                Text(session.label).font(.system(size:12,weight:.semibold))
                Text(session.pixelSize).font(.system(size:10.5,weight:.medium,design:.monospaced))
                    .foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.80)
            Spacer(minLength:0)
        }.contentShape(Rectangle()).gesture(WindowDragGesture())
    }
    private func iconButton(_ name:String,_ title:String,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:name).font(.system(size:12,weight:.semibold))
                .frame(width:23,height:26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
    private var fold: some View {
        iconButton(session.collapsed ? "chevron.down" : "chevron.up",
                   session.collapsed ? L("展开预览","Show Preview") : L("收起预览","Hide Preview")) {
            session.togglePreview()
        }
    }
    private var cancel: some View {
        iconButton("xmark",L("取消","Cancel")) { session.cancel() }
    }
    private var actions: some View {
        let pause = session.paused ? L("继续","Resume") : L("暂停","Pause")
        return HStack(spacing:8) {
            if session.collapsed {
                iconButton(session.paused ? "play.fill" : "pause.fill",pause) { session.togglePause() }
                    .disabled(session.stopped || session.finishRequested || session.length == 0)
            } else {
                Button { session.togglePause() } label: {
                    Label(pause,systemImage:session.paused ? "play.fill" : "pause.fill")
                        .frame(maxWidth:.infinity)
                }.buttonStyle(.bordered).disabled(session.stopped || session.finishRequested || session.length == 0)
            }
            Button { session.finish() } label: {
                Text(L("完成","Finish")).frame(maxWidth:session.collapsed ? nil : .infinity)
            }.buttonStyle(.borderedProminent).tint(.teal)
                .disabled(session.length == 0 || session.finishRequested)
        }.controlSize(.regular).lineLimit(1)
    }
    var body: some View {
        Group {
            if session.collapsed {
                HStack(spacing:5) { headline; fold; actions; cancel }
            } else {
                VStack(spacing:10) {
                    HStack(spacing:4) { headline; fold; cancel }
                    ZStack {
                        RoundedRectangle(cornerRadius:12,style:.continuous).fill(.black.opacity(0.12))
                        if let image = session.displayedImage {
                            Button { session.showingLatest.toggle() } label: {
                                ScrollThumbnail(image:image, horizontal:session.horizontal,
                                                fraction:session.visibleFraction, accent:accent)
                                    .padding(7).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityLabel(detail ? L("显示完整长图","Show Entire Capture") : L("查看最新区域","Show Latest Area"))
                                .help(detail ? L("点按查看完整长图","Click for the entire capture") : L("点按放大最新区域","Click to zoom in on the latest area"))
                        } else if session.length == 0 {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(L("暂无预览","Preview unavailable")).font(.caption).foregroundStyle(.secondary)
                        }
                    }.clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
                    actions
                }
            }
        }.padding(12).frame(maxWidth:.infinity,maxHeight:.infinity)
            .snapControlSurface(radius:21)
    }
}

private struct ScrollThumbnail: View {
    let image: CGImage
    let horizontal: Bool
    let fraction: CGFloat
    let accent: Color
    var body: some View {
        GeometryReader { box in
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let scale = max(0,min(box.size.width/w,box.size.height/h))
            let size = CGSize(width:w * scale,height:h * scale)
            let port = CGSize(width:horizontal ? size.width * fraction : size.width,
                              height:horizontal ? size.height : size.height * fraction)
            Image(decorative:image,scale:1).resizable().interpolation(.medium)
                .frame(width:size.width,height:size.height)
                .overlay(alignment:.bottomTrailing) {
                    if fraction < 0.995 {
                        Rectangle().strokeBorder(accent,lineWidth:1.5)
                            .frame(width:max(2,port.width),height:max(2,port.height))
                    }
                }
                .frame(width:box.size.width,height:box.size.height)
        }
    }
}

