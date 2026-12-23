import AppKit
import Carbon.HIToolbox

/// A key and the modifier keys held with it.
struct KeyCombo: Codable, Hashable {
    let code: UInt16
    /// Command, Option, Control and Shift only.
    let modifiers: UInt
    /// What the key types, for keys without a name of their own.
    let character: String

    static let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    init(_ code: Int, _ modifiers: NSEvent.ModifierFlags, _ character: String = "") {
        self.code = UInt16(code)
        self.modifiers = modifiers.intersection(Self.relevant).rawValue
        self.character = character
    }

    init(_ event: NSEvent) {
        self.init(Int(event.keyCode), event.modifierFlags, event.charactersIgnoringModifiers?.lowercased() ?? "")
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    /// The keypad's Enter works like Return.
    private var key: UInt16 { code == UInt16(kVK_ANSI_KeypadEnter) ? UInt16(kVK_Return) : code }

    static func == (a: Self, b: Self) -> Bool { a.key == b.key && a.modifiers == b.modifiers }
    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers)
    }

    private static let names: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓",
        kVK_UpArrow: "↑", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]
    var isFunctionKey: Bool { Self.functionKeys.contains(Int(code)) }
    /// Keys that type nothing, so Shift alone is enough with them.
    var isNamedKey: Bool { Self.names[Int(code)] != nil || isFunctionKey }

    var keyName: String {
        if let name = Self.names[Int(code)] { return name }
        if let index = Self.functionKeys.firstIndex(of: Int(code)) { return "F\(index + 1)" }
        return character.uppercased()
    }

    /// Such as ⇧⌘Space, in the order macOS menus use.
    var label: String {
        let flags = flags
        return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + keyName
    }

    /// The menu item key that shows the same keys, when there is one.
    var menuKey: String? {
        switch Int(code) {
        case kVK_Return, kVK_ANSI_KeypadEnter: return "\r"
        case kVK_Tab: return "\t"
        case kVK_Space: return " "
        case kVK_Delete: return "\u{8}"
        case kVK_ForwardDelete: return "\u{7F}"
        case kVK_LeftArrow: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case kVK_RightArrow: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case kVK_UpArrow: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case kVK_DownArrow: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        default:
            if let index = Self.functionKeys.firstIndex(of: Int(code)) {
                return String(UnicodeScalar(NSF1FunctionKey + index)!)
            }
            return character.isEmpty || Self.names[Int(code)] != nil ? nil : character
        }
    }

    var carbonModifiers: UInt32 {
        let flags = flags
        return (flags.contains(.command) ? UInt32(cmdKey) : 0) | (flags.contains(.shift) ? UInt32(shiftKey) : 0)
            | (flags.contains(.option) ? UInt32(optionKey) : 0) | (flags.contains(.control) ? UInt32(controlKey) : 0)
    }
}

/// The commands that can be given keyboard shortcuts.
enum ShortcutAction: String, CaseIterable, Identifiable, Codable {
    case toggle, newChat, chooseModel, toggleFast, send, sendOther, stop, browse, moveChat, deleteChat, hide, settings,
         shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggle: "Open or Hide scrap chat"
        case .newChat: "New Chat"
        case .chooseModel: "Choose Model"
        case .toggleFast: "Fast Mode"
        case .send: "Send"
        case .sendOther: "Queue or Steer Instead"
        case .stop: "Stop Reply"
        case .browse: "Recent Chats Sidebar"
        case .moveChat: "Move Chat to App"
        case .deleteChat: "Delete Chat"
        case .hide: "Hide scrap chat"
        case .settings: "Settings"
        case .shortcuts: "Keyboard Shortcuts"
        }
    }

    var detail: String? {
        switch self {
        case .toggle: "Works from any app."
        case .toggleFast: "Turns fast mode on or off, for models that have it."
        case .send: "Return sends too."
        case .sendOther: "While a reply is being written, does what Return doesn’t."
        case .browse: "Opens it, then closes it on the selected chat."
        case .moveChat: "Moves the chat chosen in the sidebar."
        case .deleteChat: "Deletes the chat chosen in the sidebar."
        case .hide: "Esc hides it too."
        default: nil
        }
    }

    var defaults: [KeyCombo] {
        switch self {
        case .toggle: [KeyCombo(kVK_Space, [.command, .shift])]
        case .newChat: [KeyCombo(kVK_ANSI_N, .command, "n"), KeyCombo(kVK_ANSI_N, [.command, .shift], "n")]
        case .chooseModel: [KeyCombo(kVK_ANSI_K, .command, "k")]
        case .toggleFast: [KeyCombo(kVK_ANSI_F, .command, "f")]
        case .send: [KeyCombo(kVK_Return, .command)]
        case .sendOther: [KeyCombo(kVK_Return, [.command, .shift])]
        case .stop: [KeyCombo(kVK_ANSI_Period, .command, ".")]
        case .browse: [KeyCombo(kVK_Tab, .shift)]
        case .moveChat: [KeyCombo(kVK_ANSI_T, .command, "t")]
        case .deleteChat: [KeyCombo(kVK_Delete, .command)]
        case .hide: [KeyCombo(kVK_ANSI_W, .command, "w")]
        case .settings: [KeyCombo(kVK_ANSI_Comma, .command, ",")]
        case .shortcuts: [KeyCombo(kVK_ANSI_Slash, .command, "/")]
        }
    }
}

/// Keys that can't be changed, listed so the window shows every key scrap chat uses.
struct FixedShortcut: Identifiable {
    let title: String
    let keys: [String]
    var id: String { title }

    static let all = [
        FixedShortcut(title: "Send, or steer a reply", keys: ["↩"]),
        FixedShortcut(title: "New line", keys: ["⇧↩"]),
        FixedShortcut(title: "Hide, or close the model list", keys: ["⎋"]),
        FixedShortcut(title: "Model button, or indent code", keys: ["⇥"]),
        FixedShortcut(title: "Move through chats and models", keys: ["↑", "↓"]),
        FixedShortcut(title: "Providers, models and thinking level", keys: ["←", "→"]),
        FixedShortcut(title: "Edit text", keys: ["⌘C", "⌘V", "⌘X", "⌘A", "⌘Z", "⇧⌘Z"]),
    ]

    /// The changeable ones can't take these.
    static let reserved: [KeyCombo: String] = [
        KeyCombo(kVK_Return, []): "sending", KeyCombo(kVK_Return, .shift): "new lines",
        KeyCombo(kVK_Escape, []): "hiding", KeyCombo(kVK_Tab, []): "the model button",
        KeyCombo(kVK_ANSI_C, .command): "Copy", KeyCombo(kVK_ANSI_V, .command): "Paste",
        KeyCombo(kVK_ANSI_X, .command): "Cut", KeyCombo(kVK_ANSI_A, .command): "Select All",
        KeyCombo(kVK_ANSI_Z, .command): "Undo", KeyCombo(kVK_ANSI_Z, [.command, .shift]): "Redo",
        KeyCombo(kVK_ANSI_Q, .command): "quitting apps",
    ]
}

/// The keyboard shortcuts in use: the defaults, with any the user changed.
@MainActor
final class Shortcuts: ObservableObject {
    static let shared = Shortcuts()

    @Published private(set) var custom: [ShortcutAction: [KeyCombo]]
    /// Set while a shortcut is being typed, so the global one doesn't fire instead.
    @Published var recording = false { didSet { if recording != oldValue { onChange?() } } }
    /// Shown in the window when another app already has the global shortcut.
    @Published var problem: String?
    /// Lets the app register the global shortcut again.
    var onChange: (() -> Void)?

    private static let key = "shortcuts"

    init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data] ?? [:]
        custom = saved.reduce(into: [:]) { found, entry in
            if let action = ShortcutAction(rawValue: entry.key),
               let keys = try? JSONDecoder().decode([KeyCombo].self, from: entry.value) {
                found[action] = keys
            }
        }
    }

    func keys(_ action: ShortcutAction) -> [KeyCombo] { custom[action] ?? action.defaults }
    func isCustom(_ action: ShortcutAction) -> Bool { custom[action] != nil }

    /// The first shortcut, such as ⌘K, or nil when there is none.
    func label(_ action: ShortcutAction) -> String? { keys(action).first?.label }
    /// " (⌘K)" for help text, or nothing.
    func hint(_ action: ShortcutAction) -> String { label(action).map { " (\($0))" } ?? "" }

    /// The command these keys give inside the panel. The global shortcut works by itself.
    func action(for event: NSEvent) -> ShortcutAction? {
        let combo = KeyCombo(event)
        return ShortcutAction.allCases.first { $0 != .toggle && keys($0).contains(combo) }
    }

    func owner(of combo: KeyCombo) -> ShortcutAction? {
        ShortcutAction.allCases.first { keys($0).contains(combo) }
    }

    /// Why the keys can't be used, if they can't.
    func problem(with combo: KeyCombo) -> String? {
        if let use = FixedShortcut.reserved[combo] { return "\(combo.label) is kept for \(use)." }
        let flags = combo.flags
        let held = !flags.intersection([.command, .option, .control]).isEmpty
        if !held, !combo.isFunctionKey, !(flags.contains(.shift) && combo.isNamedKey) {
            return "Hold ⌘, ⌥ or ⌃ too, so the keys don’t type into the message."
        }
        return nil
    }

    /// Gives the action these keys, replacing the shortcut at `index`, or adding one. Another command
    /// with the same keys loses them. Says so, or why the keys can't be used.
    @discardableResult
    func set(_ action: ShortcutAction, at index: Int?, to combo: KeyCombo) -> String? {
        if let problem = problem(with: combo) { return problem }
        var note: String?
        if let other = owner(of: combo), other != action {
            change(other, to: keys(other).filter { $0 != combo })
            note = "Taken from \(other.title)."
        }
        var list = keys(action)
        if let index, list.indices.contains(index) { list[index] = combo } else { list.append(combo) }
        var seen = Set<KeyCombo>()
        change(action, to: list.filter { seen.insert($0).inserted })
        return note
    }

    func remove(_ action: ShortcutAction, at index: Int) {
        var list = keys(action)
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        change(action, to: list)
    }

    func reset(_ action: ShortcutAction) {
        // The defaults may use keys another command was given since.
        for combo in action.defaults {
            if let other = owner(of: combo), other != action { change(other, to: keys(other).filter { $0 != combo }) }
        }
        change(action, to: nil)
    }

    func resetAll() {
        custom = [:]
        save()
    }

    private func change(_ action: ShortcutAction, to keys: [KeyCombo]?) {
        custom[action] = keys == action.defaults ? nil : keys
        save()
    }

    private func save() {
        let data = custom.reduce(into: [String: Data]()) { $0[$1.key.rawValue] = try? JSONEncoder().encode($1.value) }
        if data.isEmpty { UserDefaults.standard.removeObject(forKey: Self.key) }
        else { UserDefaults.standard.set(data, forKey: Self.key) }
        onChange?()
    }
}
