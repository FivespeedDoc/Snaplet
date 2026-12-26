import SwiftUI
import UniformTypeIdentifiers
// Use the property wrapper on SDKs where State also names a compiler macro.
typealias ViewState<Value> = SwiftUI.State<Value>


extension Color {
    static let snap = Color(nsColor: NSColor(name:nil) { appearance in
        appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ?
            NSColor(srgbRed:0.34,green:0.88,blue:0.78,alpha:1) :
            NSColor(srgbRed:0.00,green:0.44,blue:0.39,alpha:1)
    })
}

struct HoverButton: ButtonStyle {
    var radius: CGFloat = 9
    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(config:configuration,radius:radius)
    }
    struct HoverLabel: View {
        let config: ButtonStyle.Configuration
        let radius: CGFloat
        @Environment(\.isEnabled) var enabled
        @ViewState var hover = false
        var body: some View {
            config.label.contentShape(Rectangle())
                .background(Color.primary.opacity(config.isPressed ? 0.13 : (hover ? 0.075 : 0)),
                            in:RoundedRectangle(cornerRadius:radius))
                .opacity(enabled ? 1 : 0.38)
                .onHover { hover = $0 && enabled }
        }
    }
}

struct IconAction: View {
    let icon: String
    let tip: String
    let action: () -> Void
    init(_ icon:String,_ tip:String, _ action:@escaping () -> Void) {
        self.icon = icon; self.tip = tip; self.action = action
    }
    var body: some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:30,height:29)
        }.buttonStyle(HoverButton()).help(tip).accessibilityLabel(tip)
    }
}

struct KeyHint: View {
    let cmd: Command
    @ObservedObject var keys: ShortcutCenter
    var body: some View {
        if let value = keys.keys[cmd] {
            if keys.conflicts.contains(cmd) {
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange).help(L("快捷键冲突，请在设置中更改","Shortcut in use. Change it in Settings."))
            } else {
                Text(value.label).font(.system(size:11,weight:.medium,design:.rounded))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

struct Home: View {
    @ObservedObject var app: SnapApp
    @ObservedObject var history: History
    @ObservedObject var keys: ShortcutCenter
    @ViewState private var delay = 0
    @ViewState private var recording = false
    @ViewState private var tools = false
    @ViewState private var timerVisible = false
    @AppStorage("gif") var gif = false
    @AppStorage("recordCodec") var recordCodec = "hevc"
    @AppStorage("systemAudio") var systemAudio = false
    @AppStorage("microphone") var microphone = false
    @AppStorage("movieCursor") var movieCursor = true
    @AppStorage("clicks") var clicks = false

    let floating: Bool
    init(app: SnapApp,floating: Bool = false) {
        self.app = app; self.floating = floating; history = app.history; keys = app.shortcuts
    }
    private func fire(_ cmd: Command) {
        if cmd == .movie { recording = true; return }
        app.perform(cmd,delay: delay); delay = 0
    }
    private func row(_ cmd: Command) -> some View {
        Button { fire(cmd) } label: {
            HStack(spacing:11) {
                Image(systemName:cmd.icon).font(.system(size:15,weight:.medium)).frame(width:21).foregroundStyle(Color.snap)
                Text(cmd == .movie ? L("录制屏幕","Record Screen") : cmd.label)
                Spacer()
                if cmd == .movie { KeyHint(cmd:cmd,keys:keys); Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
                else { KeyHint(cmd:cmd,keys:keys) }
            }.padding(.horizontal,10).frame(height:36)
        }.buttonStyle(HoverButton())
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:4) {
                if recording || tools {
                    IconAction("chevron.left",L("返回","Back")) { recording = false; tools = false }
                    Text(recording ? L("录制屏幕","Record Screen") : L("更多工具","More Tools")).font(.system(size:15,weight:.semibold))
                } else {
                    Image(systemName:"viewfinder").font(.system(size:19,weight:.semibold)).foregroundStyle(Color.snap)
                    Text("Snaplet").font(.system(size:17,weight:.bold,design:.rounded)).padding(.leading,3)
                }
                Spacer()
                Button { timerVisible.toggle() } label: {
                    HStack(spacing:4) {
                        Image(systemName:"timer").font(.system(size:15,weight:.medium))
                        if delay != 0 { Text("\(delay)s").font(.caption) }
                    }.foregroundStyle(delay == 0 ? Color.primary : Color.snap)
                        .frame(minWidth:30,minHeight:29)
                }.buttonStyle(HoverButton()).help(L("本次操作延时","Set a delay for this capture")).accessibilityLabel(L("延时截图","Capture Timer"))
                IconAction("gearshape",L("设置","Settings")) { app.showSettings() }
                if floating {
                    IconAction("xmark",L("收起面板，保留菜单栏图标","Hide panel and keep Snaplet in the menu bar")) { app.dismiss() }.foregroundStyle(.secondary)
                }
            }.padding(.leading,8).padding(.trailing,1).padding(.bottom,13)
            if timerVisible {
                HStack(spacing:6) {
                    ForEach([0,3,5,10],id:\.self) { v in
                        Button { delay = v; timerVisible = false } label: {
                            Text(v == 0 ? L("立即","Now") : L("\(v) 秒","\(v) sec"))
                                .font(.system(size:12,weight:.medium)).frame(maxWidth:.infinity).frame(height:27)
                                .background(Color.snap.opacity(delay == v ? 0.15 : 0.04),in:Capsule())
                        }.buttonStyle(HoverButton(radius:14))
                    }
                }.padding(.bottom,11)
            }
            if app.recorder != nil || app.scroll != nil || app.countdown != nil {
                active
            } else if recording {
                recordPane
            } else if tools {
                morePane
            } else {
                HStack(spacing:8) {
                    ForEach([Command.area,.window,.display]) { cmd in
                        Button { fire(cmd) } label: {
                            VStack(spacing:5) {
                                Image(systemName:cmd.icon).font(.system(size:21,weight:.medium)).frame(height:27).foregroundStyle(Color.snap)
                                Text(cmd.tileLabel).font(.system(size:13,weight:.semibold))
                                KeyHint(cmd:cmd,keys:keys).frame(height:14)
                            }.frame(maxWidth:.infinity).frame(height:92)
                                .background(Color.snap.opacity(0.085),in:RoundedRectangle(cornerRadius:14))
                        }.buttonStyle(HoverButton(radius:14)).accessibilityLabel(cmd.label)
                    }
                }.padding(.bottom,8)
                row(.text); row(.cutout); row(.scroll); row(.movie)
                Divider().padding(.vertical,7)
                HStack {
                    Button { tools = true } label: {
                        HStack(spacing:6) {
                            Image(systemName:"ellipsis.circle")
                            Text(L("更多工具","More Tools"))
                        }.padding(.horizontal,6).frame(height:28)
                    }.buttonStyle(HoverButton())
                    Spacer()
                    Button { fire(.history) } label: {
                        HStack(spacing:5) {
                            Image(systemName:"clock.arrow.circlepath")
                            Text(L("历史记录","History"))
                            if !history.items.isEmpty { Text("\(history.items.count)").monospacedDigit().foregroundStyle(.secondary) }
                        }.padding(.horizontal,6).frame(height:28)
                    }.buttonStyle(HoverButton())
                    Spacer(minLength:0)
                    Button { NSApp.terminate(nil) } label: {
                        HStack(spacing:5) {
                            Image(systemName:"power")
                            Text(L("退出","Quit"))
                        }.padding(.horizontal,6).frame(height:28)
                    }.buttonStyle(HoverButton()).accessibilityLabel(L("退出 Snaplet","Quit Snaplet")).help(L("退出 Snaplet  ⌘Q","Quit Snaplet  ⌘Q"))
                }.font(.system(size:12)).lineLimit(1).padding(.horizontal,2)
                if !history.items.isEmpty {
                    HStack(spacing:6) {
                        ForEach(history.items.prefix(4)) { shot in
                            Button { app.restore(shot) } label: {
                                Image(decorative:shot.small,scale:1).resizable().scaledToFill()
                                    .frame(width:70,height:45).clipShape(RoundedRectangle(cornerRadius:7))
                                    .overlay(RoundedRectangle(cornerRadius:7).stroke(.primary.opacity(0.1)))
                            }.buttonStyle(.plain).help(L("恢复预览 · ","Preview · ")+shot.size).contextMenu { HistoryActions(app:app,shot:shot) }
                        }
                        Spacer(minLength:0)
                    }.padding(.top,8)
                }
                if !keys.conflicts.isEmpty {
                    Button(L("快捷键冲突，点此修改","Shortcut conflict · Edit shortcuts")) { app.showSettings(page:1) }.buttonStyle(.link).foregroundStyle(.orange).padding(.top,6)
                }
            }
        }.padding(14).frame(width:330).tint(.snap)
            .onDisappear { recording = false; tools = false; timerVisible = false; delay = 0 }
    }
    private func extra(_ name:String,_ icon:String,_ block:@escaping ()->Void) -> some View {
        Button(action:block) {
            HStack(spacing:8) {
                Image(systemName:icon).frame(width:17).foregroundStyle(Color.snap)
                Text(name).lineLimit(1)
                Spacer(minLength:0)
            }.font(.system(size:12)).padding(.horizontal,8).frame(maxWidth:.infinity).frame(height:33)
        }.buttonStyle(HoverButton())
    }
    private var morePane: some View {
        VStack(spacing:1) {
            row(.review); row(.pin); row(.color); row(.horizontal)
            row(.again).disabled(!app.capture.hasLastRegion)
            row(.last).disabled(history.items.isEmpty)
            Divider().padding(.vertical,6)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:2) {
                extra(L("打开图片标注","Open Image"),"photo") { app.pickImages(.edit) }
                extra(L("识别图片文字","Scan Image"),"text.magnifyingglass") { app.pickImages(.review) }
                extra(L("标注剪贴板图片","Edit Clipboard"),"doc.on.clipboard") { app.fromClipboard(.edit) }
                extra(L("置顶剪贴板图片","Pin Clipboard"),"pin") { app.fromClipboard(.pin) }
                extra(L("打开图片抠图","Cut Out Image"),"person.and.background.dotted") { app.pickImages(.cutout) }
                extra(L("剪贴板抠图","Cut Out Clipboard"),"clipboard") { app.fromClipboard(.cutout) }
                if app.pinCount > 0 {
                    extra(L("取消鼠标穿透","Unlock Pins"),"cursorarrow") { app.unlockPins() }
                    extra(L("关闭所有贴图","Close All Pins"),"xmark.square") { app.closePins() }
                }
            }
            Divider().padding(.vertical,6)
            HStack {
                extra(L("打开标注项目","Open Project"),"folder") { app.openProject() }
                Spacer()
                Button(L("退出 Snaplet","Quit Snaplet")) { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size:12)).padding(.trailing,6)
            }
        }
    }
    private var active: some View {
        VStack(spacing:14) {
            if app.recorder != nil {
                Label(app.timeLabel,systemImage:"record.circle.fill").foregroundStyle(.red).monospacedDigit()
                Button(L("停止录制","Stop Recording")) { app.stopMovie() }.buttonStyle(.borderedProminent).tint(.red)
            } else if let session = app.scroll {
                Text(L("滚动截图中","Capturing Scroll"))
                HStack {
                    Button(L("取消","Cancel")) { session.cancel(); app.dismiss() }
                    Button(L("完成","Finish")) { session.finish(); app.dismiss() }.buttonStyle(.borderedProminent)
                }
            } else {
                Button(L("取消倒计时","Cancel Timer")) { app.cancelDelay() }
            }
        }.frame(maxWidth:.infinity).padding(.vertical,24)
    }
    private var recordPane: some View {
        VStack(alignment:.leading,spacing:12) {
            Picker(L("格式","Format"),selection:$gif) {
                Text(recordCodec == "h264" ? "MP4 · H.264" : "MP4 · H.265").tag(false)
                Text(L("动图 · GIF","Animated GIF")).tag(true)
            }
                .pickerStyle(.segmented).labelsHidden()
            HStack {
                Toggle(L("显示指针","Show Cursor"),isOn:$movieCursor)
                Spacer(); Toggle(L("高亮点击","Show Clicks"),isOn:$clicks)
            }
            if !gif {
                HStack {
                    Toggle(L("系统声音","System Audio"),isOn:$systemAudio)
                    Spacer(); Toggle(L("麦克风","Microphone"),isOn:$microphone)
                }
            }
            Divider()
            ForEach(MovieScope.allCases,id:\.self) { scope in
                Button {
                    app.perform(.movie,delay:delay,scope:scope); recording = false; delay = 0
                } label: {
                    HStack {
                        Image(systemName:"record.circle").foregroundStyle(.red)
                        switch scope {
                        case .area: Text(L("录制区域","Record Area"))
                        case .window: Text(L("录制窗口","Record Window"))
                        case .screen: Text(L("录制全屏","Record Full Screen"))
                        }
                        Spacer()
                        if scope == .area { KeyHint(cmd:.movie,keys:keys) }
                    }.padding(.horizontal,9).frame(height:29)
                }.buttonStyle(HoverButton())
            }
            Text(L("再次按录制快捷键，或点菜单栏的红色按钮停止。","To stop, press the shortcut again or click the red button in the menu bar.")).font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal,4)
    }
}

struct HistoryActions: View {
    let app: SnapApp
    let shot: Shot
    var body: some View {
        Button(L("复制","Copy")) { app.copyShot(shot) }
        Button(L("标注","Annotate")) { if let image = Images.read(shot.original) { app.edit(image) } }
        Button(L("抠图","Cutout")) { if let image = Images.read(shot.original) { app.cutout(image) } }
        Button(L("置顶","Pin")) { if let image = Images.read(shot.original) { app.pin(image,source:shot.isHDR ? shot : nil) } }
        Button(L("识别文字","Recognize Text")) { if let image = Images.read(shot.original) { app.review(image) } }
        Button(L("另存为…","Save As…")) { app.saveShot(shot) }
        Divider()
        Button(L("移除","Remove"),role:.destructive) { app.attempt { try app.history.remove(shot.id) } }
    }
}

struct HistoryView: View {
    let app: SnapApp
    @ObservedObject var history: History
    @AppStorage(L10n.key) private var language = AppLanguage.system.rawValue
    @ViewState var selected: [UUID] = []
    @ViewState var confirm = false
    @ViewState var query = ""
    @ViewState var horizontal = false
    @ViewState var indexed: [UUID:String] = [:]
    @ViewState var searching = false
    private var visible: [Shot] {
        if query.isEmpty { return history.items }
        return history.items.filter { shot in
            shot.size.contains(query) || indexed[shot.id]?.localizedCaseInsensitiveContains(query) == true
        }
    }
    var body: some View {
        VStack(spacing:12) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField(L("搜索尺寸或图片文字","Search dimensions or text in images"),text:$query).textFieldStyle(.plain)
                if searching { ProgressView().controlSize(.small) }
                Button(L("清空…","Clear…")) { confirm = true }.disabled(history.items.isEmpty)
            }.padding(.horizontal,14).padding(.vertical,9).snapControlSurface(radius:21)
            if history.loading && history.items.isEmpty {
                ProgressView(L("正在加载历史记录…","Loading history…")).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if history.items.isEmpty {
                ContentUnavailableView(L("暂无截图","No Captures Yet"),systemImage:"photo.on.rectangle",description:Text(L("可在设置中选择历史记录的保留时间。","Choose how long to keep captures in Settings.")))
            } else if visible.isEmpty {
                ContentUnavailableView(searching ? L("正在识别…","Recognizing Text…") : L("没有匹配结果","No Results"),systemImage:"text.viewfinder")
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:166),spacing:12)],spacing:16) {
                        ForEach(visible) { shot in
                            VStack(alignment:.leading,spacing:6) {
                                Button { app.restore(shot) } label: {
                                    Image(decorative:shot.small,scale:1).resizable().scaledToFit()
                                        .frame(maxWidth:.infinity).frame(height:112)
                                        .background(.quaternary,in:RoundedRectangle(cornerRadius:10))
                                        .clipShape(RoundedRectangle(cornerRadius:10))
                                }.buttonStyle(.plain).overlay(alignment:.topLeading) {
                                    Button {
                                        if selected.contains(shot.id) { selected.removeAll { $0 == shot.id } }
                                        else { selected.append(shot.id) }
                                    } label: {
                                        Group {
                                            if let n = selected.firstIndex(of:shot.id) { Text("\(n+1)").fontWeight(.bold) }
                                            else { Image(systemName:"circle") }
                                        }.frame(width:23,height:23).background(selected.contains(shot.id) ? Color.snap : Color.black.opacity(0.5),in:Circle())
                                            .foregroundStyle(.white)
                                    }.buttonStyle(.plain).padding(6).help(L("按选择顺序拼图","Combine in selection order"))
                                }
                                HStack {
                                    Text(shot.size).monospacedDigit(); Spacer()
                                    Text(shot.date,format:.dateTime.month().day().hour().minute())
                                }.font(.caption).foregroundStyle(.secondary)
                            }.contextMenu { HistoryActions(app:app,shot:shot) }
                        }
                    }.padding(.trailing,5)
                }
            }
            Divider()
            HStack {
                if !selected.isEmpty {
                    Button(L("取消选择","Deselect All")) { selected.removeAll() }
                    Picker("",selection:$horizontal) {
                        Text(L("纵向","Vertical")).tag(false); Text(L("横向","Horizontal")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:L10n.english ? 164 : 116)
                    Spacer()
                    Button(L("合并 \(selected.count) 张并标注","Combine & Annotate (\(selected.count))")) { app.combine(selected,horizontal:horizontal); selected = [] }
                        .snapGlassAction(prominent:true).disabled(selected.count < 2)
                } else {
                    Text(L("单击预览，右键操作。点左上角圆圈可按顺序拼图。","Click to preview. Right-click for actions. Select in order to combine.")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("导入图片…","Import Image…")) { app.pickImages(.edit) }.snapGlassAction()
                }
            }.frame(height:29)
        }.padding(16).frame(minWidth:572,idealWidth:680,minHeight:350,idealHeight:530).tint(.snap)
            .environment(\.locale,L10n.locale)
            .id(language)
            .confirmationDialog(L("清空所有截图历史？","Clear all capture history?"),isPresented:$confirm) {
                Button(L("清空","Clear All"),role:.destructive) { app.attempt { try history.clear() } }
            } message: { Text(L("单独保存的文件和已复制的内容会保留。","Saved files and clipboard contents will be kept.")) }
            .onChange(of:history.items.map(\.id)) { _, ids in
                indexed = indexed.filter { ids.contains($0.key) }
                selected.removeAll { !ids.contains($0) }
            }
            .task(id:query.isEmpty ? [] : history.items.map(\.id)) {
                if query.isEmpty || history.items.isEmpty { searching = false; return }
                searching = true
                defer { if !Task.isCancelled { searching = false } }
                try? await Task.sleep(for:.milliseconds(350))
                // Don't retain a snapshot of all PNGs after removal. Re-check
                // membership on the main actor before and after each recognition.
                for id in history.items.map(\.id) {
                    if Task.isCancelled { break }
                    guard indexed[id] == nil, let shot = history.items.first(where:{ $0.id == id }),
                          let image = Images.read(shot.original) else { continue }
                    let text = try? await Recognition.text(in:image)
                    if !Task.isCancelled && history.items.contains(where:{ $0.id == id }) {
                        indexed[id] = text ?? ""
                    }
                }
            }
    }
}
