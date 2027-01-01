import AppKit
import Carbon.HIToolbox

/// The keys of every action. The core keeps the listener's own and knows which keys can be used; it writes the
/// Command key as `Ctrl`, and Option as `Alt`. While nothing is changed, the keys are those a Mac would have.
@MainActor
enum Shortcuts {
    struct Action: Equatable {
        let id: String
        let group: String
        var keys: [String]
        var isChanged: Bool
    }

    /// Where the Mac has a standard it is that; otherwise the key is the one Windows has.
    private static let usual: [String: [String]] = [
        "playPause": ["Space", "K"], "previous": ["Ctrl+Left", "Shift+P"], "next": ["Ctrl+Right", "Shift+N"],
        "skipBack": ["Ctrl+Alt+Left", "Left", "J"], "skipForward": ["Ctrl+Alt+Right", "Right", "L"],
        "shuffle": ["Ctrl+Alt+S"], "repeat": ["Ctrl+Alt+R"],
        "volumeUp": ["Ctrl+Up", "Up"], "volumeDown": ["Ctrl+Down", "Down"], "mute": ["Ctrl+Alt+Down", "M"], "equaliser": ["Ctrl+Alt+E"],
        "zoom": ["Ctrl+Alt+Z"], "fullScreen": ["F"], "compactOverlay": ["Ctrl+Shift+M"],
        "queue": ["Ctrl+Alt+U", "Q"], "lyrics": ["Ctrl+Alt+L"],
    ]

    static let names = [
        "playPause": "Play or pause", "previous": "Previous", "next": "Next", "skipBack": "Skip back", "skipForward": "Skip forward",
        "previousChapter": "Previous chapter", "nextChapter": "Next chapter", "shuffle": "Shuffle", "repeat": "Repeat", "slower": "Slower", "faster": "Faster",
        "volumeUp": "Volume up", "volumeDown": "Volume down", "mute": "Mute", "equaliser": "Equaliser", "snapshot": "Take snapshot", "zoom": "Zoom to fill",
        "rotate": "Rotate clockwise", "lookLeft": "Look left", "lookRight": "Look right", "lookUp": "Look up", "lookDown": "Look down",
        "lookCloser": "Zoom in 360° view", "lookWider": "Zoom out 360° view", "resetView": "Reset 360° view", "fullScreen": "Full screen",
        "compactOverlay": "Pop-out player", "queue": "Queue", "lyrics": "Lyrics", "cast": "Play on", "openFiles": "Open files", "openFolder": "Add folder to library",
    ]
    static let groups = [("playback", "Playback"), ("sound", "Sound"), ("video", "Video"), ("view", "View and Files")]

    private static let preset = "Player.ShortcutPreset"
    private static let own = "Player.Shortcuts"
    private static var kept: [Action]?
    private static var owners: [String: String] = [:]

    static var isCustom: Bool { Settings.shared.string(preset) == "Custom" }

    static var all: [Action] {
        if let kept { return kept }
        let read = (Settings.shared.call("shortcuts.all") as? [JSON] ?? []).compactMap { one -> Action? in
            guard let id = one["id"] as? String else { return nil }
            return Action(id: id, group: one["group"] as? String ?? "", keys: one["keys"] as? [String] ?? [], isChanged: false)
        }
        // What the Mac moves away from its usual action must not stay with it on Windows' account.
        let moved = Set(usual.values.joined())
        let standard = Dictionary(uniqueKeysWithValues: read.map { action in
            (action.id, usual[action.id] ?? windows(action.id).filter { !moved.contains($0) })
        })
        defaults = standard
        let made = read.map { action in
            let keys = isCustom ? action.keys : standard[action.id] ?? []
            return Action(id: action.id, group: action.group, keys: keys, isChanged: keys != standard[action.id])
        }
        kept = made
        owners = Dictionary(made.flatMap { action in action.keys.map { ($0, action.id) } }, uniquingKeysWith: { first, _ in first })
        return made
    }

    private static var defaults: [String: [String]] = [:]

    /// The core only tells its usual keys while no others are chosen, so those that are the same here are listed.
    private static func windows(_ id: String) -> [String] {
        ["snapshot": ["S", "Shift+S"], "rotate": ["Ctrl+Shift+R"], "lookLeft": ["Shift+Left", "NumPad4"], "lookRight": ["Shift+Right", "NumPad6"],
         "lookUp": ["Shift+Up", "NumPad8"], "lookDown": ["Shift+Down", "NumPad2"], "lookCloser": ["Plus", "Add"], "lookWider": ["Minus", "Subtract"],
         "resetView": ["R", "NumPad5"], "cast": ["Ctrl+K"], "openFiles": ["Ctrl+O"]][id] ?? []
    }

    static func keys(_ id: String) -> [String] { all.first { $0.id == id }?.keys ?? [] }
    static func owner(_ key: String) -> String? { _ = all; return owners[key] }

    static func isUsable(_ key: String) -> Bool {
        (Settings.shared.call("shortcuts.useOf", ["key": key]) as? JSON)?["isUsable"] as? Bool ?? false
    }

    // MARK: Changing them

    /// What the settings have, for taking a change back.
    typealias State = (preset: String, own: String)
    static var state: State {
        get { (Settings.shared.string(preset), Settings.shared.string(own)) }
        set {
            Settings.shared.set(own, newValue.own)
            Settings.shared.set(preset, newValue.preset)
            changed()
        }
    }

    /// Gives an action a key, in the place of `old` when it has that one. The action that had the key loses it.
    static func give(_ id: String, _ key: String, insteadOf old: String? = nil) {
        edit(id) { keys in
            if key != old { keys.removeAll { $0 == key } }
            if let old, let place = keys.firstIndex(of: old) { keys[place] = key } else { keys.append(key) }
        }
    }

    static func take(_ id: String, _ key: String) { edit(id) { $0.removeAll { $0 == key } } }
    static func reset(_ id: String) { edit(id) { $0 = defaults[id] ?? [] } }

    static func useCustom(_ isOn: Bool) {
        _ = Settings.shared.call("shortcuts.useCustom", ["isCustom": isOn])
        changed()
    }

    static func resetAll() {
        _ = Settings.shared.call("shortcuts.resetAll")
        changed()
    }

    private static func edit(_ id: String, _ change: (inout [String]) -> Void) {
        var all = all
        guard let place = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[place].keys)
        let given = Set(all[place].keys)
        for index in all.indices where index != place { all[index].keys.removeAll(where: given.contains) }
        // A line for each action, so that the core's own usual keys are nowhere in between.
        state = ("Custom", all.map { ([$0.id] + $0.keys).joined(separator: "\t") }.joined(separator: "\n"))
    }

    private static func changed() {
        kept = nil
        if let menu = NSApp.mainMenu { dress(menu) }
        Settings.shared.told(own)
    }

    // MARK: Keys

    private static let special: [Int: String] = [
        kVK_Space: "Space", kVK_LeftArrow: "Left", kVK_RightArrow: "Right", kVK_UpArrow: "Up", kVK_DownArrow: "Down", kVK_Home: "Home", kVK_End: "End",
        kVK_PageUp: "PageUp", kVK_PageDown: "PageDown", kVK_Help: "Insert", kVK_ForwardDelete: "Delete", kVK_Delete: "Backspace",
        kVK_ANSI_KeypadPlus: "Add", kVK_ANSI_KeypadMinus: "Subtract", kVK_ANSI_KeypadMultiply: "Multiply", kVK_ANSI_KeypadDivide: "Divide", kVK_ANSI_KeypadDecimal: "Decimal",
        kVK_ANSI_Keypad0: "NumPad0", kVK_ANSI_Keypad1: "NumPad1", kVK_ANSI_Keypad2: "NumPad2", kVK_ANSI_Keypad3: "NumPad3", kVK_ANSI_Keypad4: "NumPad4",
        kVK_ANSI_Keypad5: "NumPad5", kVK_ANSI_Keypad6: "NumPad6", kVK_ANSI_Keypad7: "NumPad7", kVK_ANSI_Keypad8: "NumPad8", kVK_ANSI_Keypad9: "NumPad9",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
        kVK_ANSI_Equal: "Plus", kVK_ANSI_Minus: "Minus", kVK_ANSI_Comma: "Comma", kVK_ANSI_Period: "Period", kVK_ANSI_Semicolon: "Oem1", kVK_ANSI_Slash: "Oem2",
        kVK_ANSI_Grave: "Oem3", kVK_ANSI_LeftBracket: "Oem4", kVK_ANSI_Backslash: "Oem5", kVK_ANSI_RightBracket: "Oem6", kVK_ANSI_Quote: "Oem7", kVK_ISO_Section: "Oem102",
    ]
    private static let digits: [Int: String] = [
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
    ]

    /// How the core writes the key of an event. Null for one it cannot, such as any with the Control key.
    static func key(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags
        guard !flags.contains(.control) else { return nil }
        let code = Int(event.keyCode)
        var name = special[code] ?? digits[code]
        if name == nil {
            // Letters go by the layout, not by where they are.
            let letter = event.charactersIgnoringModifiers?.uppercased() ?? ""
            if letter.count == 1, ("A"..."Z").contains(letter) { name = letter }
        }
        guard let name else { return nil }
        return ([(.command, "Ctrl"), (.option, "Alt"), (.shift, "Shift")] as [(NSEvent.ModifierFlags, String)]).filter { flags.contains($0.0) }.map(\.1).joined(separator: "+")
            .appending(flags.isDisjoint(with: [.command, .option, .shift]) ? name : "+" + name)
    }

    private static let shown = [
        "Space": "Space", "Left": "←", "Right": "→", "Up": "↑", "Down": "↓", "Home": "↖", "End": "↘", "PageUp": "⇞", "PageDown": "⇟", "Insert": "Help",
        "Delete": "⌦", "Backspace": "⌫", "Add": "Keypad +", "Subtract": "Keypad −", "Multiply": "Keypad *", "Divide": "Keypad /", "Decimal": "Keypad .",
        "Plus": "=", "Minus": "-", "Comma": ",", "Period": ".", "Oem1": ";", "Oem2": "/", "Oem3": "`", "Oem4": "[", "Oem5": "\\", "Oem6": "]", "Oem7": "'", "Oem102": "§",
    ]

    private static func split(_ key: String) -> (flags: NSEvent.ModifierFlags, name: String) {
        var parts = key.split(separator: "+").map(String.init)
        let name = parts.popLast() ?? ""
        var flags: NSEvent.ModifierFlags = []
        if parts.contains("Ctrl") { flags.insert(.command) }
        if parts.contains("Alt") { flags.insert(.option) }
        if parts.contains("Shift") { flags.insert(.shift) }
        return (flags, name)
    }

    /// As a menu writes it: ⌥⇧⌘E.
    static func text(_ key: String) -> String {
        let (flags, name) = split(key)
        let held = (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
        return held + (shown[name] ?? (name.hasPrefix("NumPad") ? "Keypad " + name.dropFirst(6) : name))
    }

    /// Words with the key of a command after them, if it has one.
    static func tip(_ words: String, _ id: String) -> String { keys(id).first.map { "\(words) (\(text($0)))" } ?? words }

    /// As it is read out.
    static func spoken(_ key: String) -> String {
        let (flags, name) = split(key)
        let held = [flags.contains(.option) ? "Option" : nil, flags.contains(.shift) ? "Shift" : nil, flags.contains(.command) ? "Command" : nil].compactMap { $0 }
        return (held + [name.replacingOccurrences(of: "NumPad", with: "Keypad ")]).joined(separator: "-")
    }

    static func equivalent(_ key: String) -> (key: String, flags: NSEvent.ModifierFlags)? {
        let (flags, name) = split(key)
        let arrows = ["Left": NSLeftArrowFunctionKey, "Right": NSRightArrowFunctionKey, "Up": NSUpArrowFunctionKey, "Down": NSDownArrowFunctionKey, "Home": NSHomeFunctionKey,
                      "End": NSEndFunctionKey, "PageUp": NSPageUpFunctionKey, "PageDown": NSPageDownFunctionKey, "Delete": NSDeleteFunctionKey, "Backspace": 8]
        if name == "Space" { return (" ", flags) }
        if let code = arrows[name] { return (String(UnicodeScalar(code)!), flags) }
        if name.count > 1, name.hasPrefix("F"), let number = Int(name.dropFirst()) { return (String(UnicodeScalar(NSF1FunctionKey + number - 1)!), flags) }
        if name.count == 1 { return (name.lowercased(), flags) }
        return shown[name].flatMap { $0.count == 1 ? ($0, flags) : nil }
    }

    // MARK: The menu bar

    private static let mark = "shortcut."

    /// A menu item for one of the commands, with its key.
    static func item(_ id: String, _ title: String? = nil) -> NSMenuItem {
        let command = Commands.all[id]
        let item = ActionItem(title ?? command?.title ?? names[id] ?? id, on: command?.isOn() ?? false) { Commands.run(id) }
        item.refresh = { item in
            guard let command = Commands.all[id] else { return false }
            item.state = command.isOn() ? .on : .off
            return command.isAvailable()
        }
        return tie(item, to: id)
    }

    /// Has an item show the key of an action, whichever that is.
    @discardableResult
    static func tie(_ item: NSMenuItem, to id: String) -> NSMenuItem {
        item.identifier = .init(mark + id)
        dress(item)
        return item
    }

    private static func dress(_ item: NSMenuItem) {
        guard let name = item.identifier?.rawValue, name.hasPrefix(mark) else { return }
        let first = keys(String(name.dropFirst(mark.count))).lazy.compactMap(equivalent).first
        item.keyEquivalent = first?.key ?? ""
        item.keyEquivalentModifierMask = first?.flags ?? []
    }

    private static func dress(_ menu: NSMenu) {
        for item in menu.items {
            dress(item)
            if let below = item.submenu { dress(below) }
        }
    }

    /// The fixed menu item that has a key, such as Quit.
    static func menuItem(_ key: String) -> String? {
        guard let wanted = equivalent(key), let menu = NSApp.mainMenu else { return nil }
        func find(_ menu: NSMenu) -> String? {
            for item in menu.items {
                if let below = item.submenu, let found = find(below) { return found }
                guard item.identifier?.rawValue.hasPrefix(mark) != true, !item.keyEquivalent.isEmpty else { continue }
                var flags = item.keyEquivalentModifierMask.intersection([.command, .option, .shift, .control])
                if item.keyEquivalent != item.keyEquivalent.lowercased() { flags.insert(.shift) }
                if item.keyEquivalent.lowercased() == wanted.key, flags == wanted.flags { return item.title }
            }
            return nil
        }
        return find(menu)
    }

    // MARK: Listening

    private static var monitor: Any?
    /// Those that go on while the key is held.
    private static let goesOn: Set<String> = ["volumeUp", "volumeDown", "skipBack", "skipForward", "slower", "faster", "lookLeft", "lookRight", "lookUp", "lookDown", "lookCloser", "lookWider"]

    /// The one place where keys become commands.
    static func listen() {
        guard monitor == nil else { return }
        NotificationCenter.default.addObserver(forName: .settingChanged, object: nil, queue: .main) { note in
            guard let key = note.object as? String, key == "Player.Shortcuts" || key == "Player.ShortcutPreset" else { return }
            MainActor.assumeIsolated {
                kept = nil
                if let menu = NSApp.mainMenu { dress(menu) }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handled(event) } ? nil : event
        }
    }

    static func handled(_ event: NSEvent) -> Bool {
        guard let window = event.window, window !== SettingsWindow.window, window.attachedSheet == nil, window.sheetParent == nil, NSApp.modalWindow == nil,
              !(window is NSOpenPanel), !(window is NSSavePanel) else { return false }
        let focus = window.firstResponder
        let code = Int(event.keyCode)
        if code == kVK_Escape, let root = RootViewController.current, window === root.view.window, root.isShowingPlayer, !window.styleMask.contains(.fullScreen), !(focus is NSText) {
            root.hidePlayer()
            return true
        }
        if let root = RootViewController.current, window === root.view.window, !(focus is NSText), root.pressed(event) { return true }
        // Cover Flow is gone through with the keys that otherwise seek and change the volume.
        if let root = RootViewController.current, window === root.view.window, root.flowTakes(event) { return true }
        guard let key = key(event) else { return false }
        let hasCommand = event.modifierFlags.contains(.command)
        let isArrow = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(code)
        if let words = focus as? NSText {
            // Command with an arrow moves in the text that is being written, and not to another song.
            guard hasCommand, isArrow else { return false }
            words.keyDown(with: event)
            return true
        }
        guard let id = owner(key) else { return false }
        if !hasCommand {
            let isSpace = code == kVK_Space
            // Lists move with the arrows and find by letters. A button or slider that has the focus is worked with Space or the arrows.
            if focus is NSTableView || focus is NSCollectionView { if !isSpace, special[code]?.hasPrefix("F") != true { return false } }
            else if focus is NSControl, isSpace || isArrow { return false }
        }
        guard Commands.all[id]?.isAvailable() == true else { return false }
        if !event.isARepeat || goesOn.contains(id) { Commands.run(id) }
        return true
    }
}
