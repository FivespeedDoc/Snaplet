import AppKit
import Carbon.HIToolbox

enum CaptureMode: Int, CaseIterable { case area = 4, window = 5, display = 3, text = 2 }

enum Command: Int, CaseIterable, Identifiable {
    case area, window, display, text, scroll, movie, color, pin, history, last, review, horizontal, again, menu, cutout
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .area: L("区域截图","Capture Area")
        case .window: L("窗口截图","Capture Window")
        case .display: L("全屏截图","Capture Full Screen")
        case .text: L("提取文字与扫码","Extract Text & Scan Codes")
        case .scroll: L("滚动长截图","Scrolling Capture")
        case .movie: L("录制区域","Record Area")
        case .color: L("屏幕取色","Pick a Color")
        case .pin: L("截取并置顶","Capture & Pin")
        case .history: L("截图历史","Capture History")
        case .last: L("恢复上次预览","Show Last Preview")
        case .review: L("框选并校对文字","Capture & Review Text")
        case .horizontal: L("横向长截图","Horizontal Capture")
        case .again: L("重截上次区域","Capture Last Area")
        case .menu: L("打开菜单","Show Panel")
        case .cutout: L("框选抠图","Capture & Cut Out")
        }
    }
    var tileLabel: String {
        switch self {
        case .area: L("区域","Area")
        case .window: L("窗口","Window")
        case .display: L("全屏","Full Screen")
        default: label
        }
    }
    var icon: String {
        ["viewfinder", "macwindow", "display", "text.viewfinder", "arrow.down.to.line",
         "record.circle", "eyedropper", "pin", "clock.arrow.circlepath", "arrow.uturn.backward",
         "text.magnifyingglass", "arrow.right.to.line", "arrow.clockwise", "menubar.rectangle", "person.and.background.dotted"][rawValue]
    }
    var defaultKey: BindingKey? {
        if self == .menu { return BindingKey(code:18, flags:UInt32(controlKey|shiftKey)) }
        guard rawValue < 6 else { return nil }
        return BindingKey(code: UInt32([21, 23, 20, 19, 22, 26][rawValue]), flags: UInt32(controlKey | shiftKey))
    }
}

struct BindingKey: Codable, Hashable {
    let code, flags: UInt32
    static let modifiers: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]
    static let names: [UInt32: String] = [
        0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",
        12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",
        24:"=",25:"9",26:"7",27:"-",28:"8",29:"0",30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",37:"L",
        38:"J",40:"K",41:";",43:",",44:"/",45:"N",46:"M",47:".",49:"Space",50:"\u{60}",
        122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",100:"F8",101:"F9",109:"F10",103:"F11",111:"F12"]
    var label: String {
        Self.modifiers.filter { flags & UInt32($0.1) != 0 }.map { $0.2 }.joined() + (code == 49 ? L("空格","Space") : Self.names[code] ?? "")
    }
    var isValid: Bool {
        let allowed = Self.modifiers.reduce(UInt32(0)) { $0 | UInt32($1.1) }
        return Self.names[code] != nil && flags & ~allowed == 0 && flags.nonzeroBitCount >= 2
    }
    static func from(_ e: NSEvent) -> Self {
        .init(code: UInt32(e.keyCode), flags: modifiers.filter { e.modifierFlags.contains($0.0) }.reduce(0) { $0 | UInt32($1.1) })
    }
}

final class ShortcutCenter: ObservableObject {
    @Published private(set) var keys = [Command: BindingKey]()
    @Published private(set) var conflicts = Set<Command>()
    @Published var listening: Command?
    @Published var hint: String?
    var action: ((Command) -> Void)?
    private var handler: EventHandlerRef?
    private var monitor: Any?
    private var localMenu: Any?
    private var tokens = [UInt32: (Command, EventHotKeyRef)]()
    private var held = Set<UInt32>()
    private var serial: UInt32 = 0
    private static let signature: OSType = 0x534e504c

    init() {
        var spec = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == ShortcutCenter.signature else { return OSStatus(eventNotHandledErr) }
            let center = Unmanaged<ShortcutCenter>.fromOpaque(context).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                center.held.remove(id.id)
            } else if let entry = center.tokens[id.id], center.held.insert(id.id).inserted {
                center.action?(entry.0)
            }
            return noErr
        }, 2, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    func load() {
        if let data = UserDefaults.standard.data(forKey: "bindings"),
           let saved = try? JSONDecoder().decode([Int: BindingKey].self, from: data) {
            for (raw, key) in saved where key.isValid {
                if let cmd = Command(rawValue: raw) { keys[cmd] = key }
            }
        } else { keys = Self.defaults }
        register()
        // Keyboard events sent directly to the app (e.g. by virtual keyboards)
        // may bypass the Carbon event target. Handle only the menu gesture here.
        localMenu = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, self.listening == nil, !self.conflicts.contains(.menu),
                  let assigned = self.keys[.menu], assigned.code == UInt32(event.keyCode),
                  assigned == BindingKey.from(event) else { return event }
            if !event.isARepeat { self.action?(.menu) }
            return nil
        }
    }
    private static var defaults: [Command: BindingKey] {
        Dictionary(uniqueKeysWithValues: Command.allCases.compactMap { cmd in cmd.defaultKey.map { (cmd, $0) } })
    }
    #if TESTS
    func previewDefaults() { keys = Self.defaults }
    #endif
    func reset() { keys = Self.defaults; stopListening(save:true) }
    func clear(_ cmd: Command) { keys[cmd] = nil; stopListening(save:true) }
    private func register() {
        unregister()
        conflicts.removeAll()
        for (cmd, key) in keys {
            serial &+= 1
            var token: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: serial)
            if handler != nil, RegisterEventHotKey(key.code, key.flags, id, GetApplicationEventTarget(), 0, &token) == noErr,
               let token { tokens[serial] = (cmd, token) }
            else { conflicts.insert(cmd) }
        }
    }
    private func unregister() {
        tokens.values.forEach { UnregisterEventHotKey($0.1) }
        tokens.removeAll(); held.removeAll()
    }
    func listen(_ cmd: Command) {
        if listening != nil { stopListening() }
        unregister()
        listening = cmd
        hint = L("按下两个修饰键和一个字母、数字或功能键，Esc 取消。","Press two modifiers and a letter, number or function key. Esc cancels.")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.listening == cmd else { return event }
            if event.keyCode == 53 { self.stopListening(); return nil }
            let key = BindingKey.from(event)
            guard key.isValid else { self.hint = L("请加上至少两个修饰键。","Use at least two modifier keys."); return nil }
            if let other = self.keys.first(where: { $0.value == key && $0.key != cmd }) {
                self.hint = L("这个组合已分配给「\(other.key.label)」。","Already assigned to “\(other.key.label)”."); return nil
            }
            self.keys[cmd] = key
            self.stopListening(save:true)
            return nil
        }
    }
    func stopListening(save: Bool = false) {
        guard listening != nil || save else { return }
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        listening = nil; hint = nil
        if save {
            let map = Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) })
            UserDefaults.standard.set(try? JSONEncoder().encode(map), forKey:"bindings")
        }
        register()
    }
    deinit {
        if let localMenu { NSEvent.removeMonitor(localMenu) }
        if let monitor { NSEvent.removeMonitor(monitor) }
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }
}

