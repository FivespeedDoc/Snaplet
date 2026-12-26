import SwiftUI

struct PreferencesView: View {
    let app: SnapApp
    @ViewState var page: Int
    @ObservedObject var keys: ShortcutCenter
    @ViewState private var language = L10n.preference
    @AppStorage("after") var after = "copy"
    @AppStorage("preview") var preview = true
    @AppStorage("previewSeconds") var seconds = 8
    @AppStorage("corner") var corner = 0
    @AppStorage("hdrScreenshots") var hdr = true
    @AppStorage("fileFormat") var format = "png"
    @AppStorage("autosave") var autosave = false
    @AppStorage("folderName") var folder = ""
    @AppStorage("hideIcons") var hideIcons = false
    @AppStorage("shadow") var shadow = false
    @AppStorage("cursor") var cursor = false
    @AppStorage("historyDays") var days = 0
    @AppStorage("movieCursor") var movieCursor = true
    @AppStorage("clicks") var clicks = false
    @AppStorage("systemAudio") var systemAudio = false
    @AppStorage("microphone") var microphone = false
    @AppStorage("fps") var fps = 30
    @AppStorage("edge") var edge = 2560
    @AppStorage("recordCodec") var recordCodec = "hevc"
    @AppStorage("gif") var gif = false
    @AppStorage("localClipboard") var localClipboard = false

    var body: some View {
        VStack(spacing:2) {
            Picker("",selection:$page) {
                Text(L("截图","Capture")).tag(0); Text(L("快捷键","Shortcuts")).tag(1); Text(L("录屏","Recording")).tag(2); Text(L("数据与权限","Privacy")).tag(3)
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal,18).padding(.top,12)
            Form {
                switch page {
                case 1: keyboard
                case 2: video
                case 3: privacy
                default: general
                }
            }.formStyle(.grouped).id(language)
        }.frame(width:510,height:604).tint(.snap)
            .environment(\.locale,L10n.locale)
            .onChange(of:page) { _,_ in keys.stopListening() }
            .onDisappear { keys.stopListening() }
    }
    private var general: some View {
        Group {
            Section {
                Picker(L("界面语言","Language"),selection:Binding(get:{language},set:{ app.setLanguage($0); language = $0 })) {
                    Text(L("跟随系统","System Default")).tag(AppLanguage.system)
                    Text("简体中文").tag(AppLanguage.chinese)
                    Text("English").tag(AppLanguage.english)
                }
            }
            Section(L("截取后","After Capture")) {
                Picker(L("默认操作","Default action"),selection:$after) {
                    Text(L("复制图片","Copy Image")).tag("copy"); Text(L("直接标注","Annotate")).tag("edit")
                    Text(L("置顶贴图","Pin to Screen")).tag("pin"); Text(L("仅预览","Preview Only")).tag("preview")
                }
                if after == "copy" {
                    Toggle(L("显示快捷预览","Show quick preview"),isOn:$preview)
                }
                if after == "preview" || (after == "copy" && preview) {
                    Picker(L("预览位置","Preview position"),selection:$corner) {
                        Text(L("右下","Bottom Right")).tag(0); Text(L("左下","Bottom Left")).tag(1); Text(L("右上","Top Right")).tag(2); Text(L("左上","Top Left")).tag(3)
                    }
                    Picker(L("停留时间","Dismiss after"),selection:$seconds) {
                        ForEach([4,8,15,0],id:\.self) { v in Text(v == 0 ? L("手动关闭","Keep Open") : L("\(v) 秒","\(v) sec")).tag(v) }
                    }
                }
            }
            Section(L("画面","Appearance")) {
                Toggle(L("窗口截图保留阴影","Include window shadows"),isOn:$shadow)
                Toggle(L("截图包含鼠标指针","Include the pointer in screenshots"),isOn:$cursor)
                Toggle(L("截屏时隐藏 Finder 桌面图标","Hide desktop icons during capture"),isOn:$hideIcons)
            }
            Section(L("文件","Files")) {
                Toggle(L("HDR 截图 · HEIC 增益图","HDR Screenshots · HEIC Gain Map"),isOn:$hdr)
                    .help(L("检测到 HDR 高光时保存为含增益图的 HEIC，其余截图使用默认格式。","Use HEIC with a gain map for HDR highlights. Other captures use the default format."))
                Picker(L("默认格式","Default format"),selection:$format) {
                    ForEach(Format.allCases,id:\.self) { f in Text(f.name).tag(f.rawValue) }
                }
                Toggle(L("自动保存原始截图","Automatically save original captures"),isOn:Binding(get:{ autosave },set:{ new in
                    if new && folder.isEmpty { app.attempt { try Images.chooseFolder() } }
                    else { autosave = new }
                }))
                if !folder.isEmpty {
                    LabeledContent(L("保存到","Save to")) { Button(folder+"…") { app.attempt { try Images.chooseFolder() } } }
                }
            }
        }
    }
    private var keyboard: some View {
        Group {
            Section {
                HStack {
                    Text(keys.hint ?? L("点击组合键可重新录制。录屏时再按一次录制快捷键即可停止。","Click a shortcut to change it. Press the recording shortcut again to stop."))
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
                    Spacer(); Button(L("恢复默认","Reset All")) { keys.reset() }
                }
            }
            Section {
                ForEach(Command.allCases) { cmd in
                    HStack {
                        Label(cmd.label,systemImage:cmd.icon)
                        Spacer()
                        if keys.conflicts.contains(cmd) { Text(L("已占用","In use")).font(.caption).foregroundStyle(.orange) }
                        Button { keys.listen(cmd) } label: {
                            Text(keys.listening == cmd ? L("请按键…","Press keys…") : keys.keys[cmd]?.label ?? L("未设置","Not set")).frame(minWidth:84)
                        }.disabled(keys.listening == cmd)
                        Button { keys.clear(cmd) } label: { Image(systemName:"xmark.circle") }
                            .buttonStyle(.borderless).disabled(keys.keys[cmd] == nil).help(L("取消此快捷键","Remove shortcut"))
                    }
                }
            }
        }
    }
    private var video: some View {
        Group {
            Section(L("录制","Recording")) {
                Picker(L("首选导出格式","Preferred export format"),selection:$gif) { Text("MP4").tag(false); Text("GIF").tag(true) }
                Picker(L("视频编码","Video codec"),selection:$recordCodec) {
                    Text(L("H.265 · 高效","H.265 · High Efficiency")).tag("hevc")
                    Text(L("H.264 · 兼容","H.264 · Compatibility")).tag("h264")
                }
                if recordCodec == "hevc" {
                    Text(L("优先直录 H.265。无法直录时，先录 H.264，再在导出 MP4 时转换。",
                           "Records H.265 directly when available. Otherwise, Snaplet records H.264 and converts it on MP4 export."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Picker(L("最高帧率","Maximum frame rate"),selection:$fps) {
                    ForEach([24,30,60],id:\.self) { f in Text("\(f) fps").tag(f) }
                }
                Picker(L("长边上限","Longest side"),selection:$edge) {
                    ForEach([1280,1920,2560,3840],id:\.self) { e in Text("\(String(e)) px").tag(e) }
                }
                Toggle(L("显示鼠标指针","Show pointer"),isOn:$movieCursor)
                Toggle(L("高亮鼠标点击","Highlight clicks"),isOn:$clicks)
            }
            Section(L("声音","Audio")) {
                Toggle(L("系统声音","System Audio"),isOn:$systemAudio).disabled(gif)
                Toggle(L("麦克风","Microphone"),isOn:$microphone).disabled(gif)
                Text(gif ? L("选择 GIF 时不录制声音。","GIF recordings have no audio.") : L("系统声音可能包含其他应用的音频。启用麦克风后，首次录制需授权。","System audio may include other apps. You’ll be asked for microphone access the first time you use it."))
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
    }
    private var privacy: some View {
        Group {
            Section(L("历史与剪贴板","History & Clipboard")) {
                Picker(L("保留历史","Keep captures"),selection:$days) {
                    Text(L("关闭","Off")).tag(-1); Text(L("仅本次运行","Until Quit")).tag(0)
                    ForEach([1,7,30],id:\.self) { d in Text(L("\(d) 天",d == 1 ? "1 day" : "\(d) days")).tag(d) }
                }.onChange(of:days) { _,_ in
                    app.updateRetentionTimer()
                    app.attempt { try app.history.prune() }
                }
                Text(L("最多 30 张、120 MB。按天保留时，新截图将以原图保存在本机应用容器。关闭历史或切回仅本次运行会清除磁盘历史。","Up to 30 images or 120 MB. Timed retention stores originals locally. Off and Until Quit erase the history on disk."))
                    .font(.callout).foregroundStyle(.secondary)
                Toggle(L("复制时仅限本机使用","Keep copied items on this Mac"),isOn:$localClipboard)
                Text(L("系统剪贴板及其他剪贴板工具可能保留原图。处理敏感内容时建议关闭历史和自动保存，并将默认操作改为直接标注。","Clipboard tools can retain originals. For sensitive captures, turn off history and auto-save, then select Annotate as the default action."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(L("系统权限","Permissions")) {
                Button(L("打开屏幕录制权限设置…","Open Screen Recording Settings…")) { app.privacySettings() }
                Text(L("截图和录屏通过 ScreenCaptureKit 获取画面，文字与条码使用本机 Vision 识别。可通过打开图片直接使用标注和识别。","Snaplet captures with ScreenCaptureKit and recognizes text and barcodes on device with Vision. Imported images need no screen access."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
                Text(L("Snaplet \(version)  ·  Apple 芯片  ·  macOS 15+","Snaplet \(version)  ·  Apple silicon  ·  macOS 15+")).foregroundStyle(.secondary)
            }
        }
    }
}
