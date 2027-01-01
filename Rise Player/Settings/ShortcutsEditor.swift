import AppKit

/// The sheet that shows every shortcut, and changes them.
final class ShortcutsEditor: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    static func show(over window: NSWindow? = nil) {
        guard let window = window ?? SettingsWindow.host, window.attachedSheet == nil else { return }
        window.contentViewController?.presentAsSheet(ShortcutsEditor())
    }

    private enum Row { case heading(String), action(Shortcuts.Action) }

    private let table = NSTableView()
    private let board = KeyboardView()
    private let preset = NSPopUpButton()
    private let message = label("Select a key to change it.", 12, .regular, .secondaryLabelColor)
    private var useIt: NSButton!
    private var cancelIt: NSButton!
    private var boardButton: NSButton!
    private var rows: [Row] = []
    private var monitor: Any?
    private var observer: Any?
    private var waiting: (id: String, old: String?)?
    private var wanted: (id: String, old: String?, key: String)?
    private let undos = UndoManager()
    override var undoManager: UndoManager? { undos }

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }

    override func loadView() {
        view = SheetView { [weak self] in self?.dismiss(nil) }
        view.size(640, nil)
        let title = label("Keyboard Shortcuts", 15, .semibold)
        preset.addItems(withTitles: ["Default", "Custom"])
        preset.setAccessibilityLabel("Shortcuts")
        preset.act { [weak self] in
            guard let self else { return }
            change("Change Shortcuts") { Shortcuts.useCustom(self.preset.indexOfSelectedItem == 1) }
        }
        table.headerView = nil
        table.style = .inset
        table.selectionHighlightStyle = .none
        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Actions")
        table.refusesFirstResponder = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        boardButton = LibrarySettings.push("Show Keyboard") { _ in
            Settings.shared.set("Player.ShortcutsKeyboard", !Settings.shared.bool("Player.ShortcutsKeyboard"))
        }
        useIt = LibrarySettings.push("Use It Here") { [weak self] _ in self?.replace() }
        cancelIt = LibrarySettings.push("Cancel") { [weak self] _ in self?.rest() }
        let resetAll = LibrarySettings.push("Reset All…") { [weak self] _ in
            guard let self else { return }
            SettingsReset.ask("Reset all keyboard shortcuts?", "Every action goes back to its usual keys.", over: view.window) { self.change("Reset Shortcuts", Shortcuts.resetAll) }
        }
        let done = LibrarySettings.push("Done") { [weak self] _ in self?.dismiss(nil) }
        done.keyEquivalent = "\r"
        message.lineBreakMode = .byTruncatingTail
        let top = stack(.horizontal, 8, [title, NSView(), preset])
        let told = stack(.horizontal, 8, [message, NSView(), useIt, cancelIt])
        let bottom = stack(.horizontal, 8, [resetAll, boardButton, NSView(), done])
        let column = stack(.vertical, 12, [top, board, scroll, told, bottom])
        view.add(column)
        column.fill(view, 20)
        for part in [top, scroll, told, bottom, board] as [NSView] { part.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        scroll.heightAnchor.constraint(equalToConstant: 330).isActive = true
        told.heightAnchor.constraint(equalToConstant: 24).isActive = true
        observer = NotificationCenter.default.addObserver(forName: .settingChanged, object: nil, queue: .main) { [weak self] note in
            let key = note.object as? String ?? ""
            if key.hasPrefix("Player.Shortcut") { MainActor.assumeIsolated { self?.reload() } }
        }
        reload()
        rest()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, event.window === view.window else { return event }
            return MainActor.assumeIsolated { self.took(event) } ? nil : event
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        monitor = nil
    }

    private func reload() {
        let all = Shortcuts.all
        rows = Shortcuts.groups.flatMap { id, name -> [Row] in
            let own = all.filter { $0.group == id }
            return own.isEmpty ? [] : [.heading(name)] + own.map { .action($0) }
        }
        table.reloadData()
        preset.selectItem(at: Shortcuts.isCustom ? 1 : 0)
        let isShown = Settings.shared.bool("Player.ShortcutsKeyboard")
        board.isHidden = !isShown
        board.needsDisplay = true
        boardButton.title = isShown ? "Hide Keyboard" : "Show Keyboard"
    }

    // MARK: Taking a key

    func wait(for id: String, insteadOf old: String?) {
        waiting = (id, old)
        wanted = nil
        let name = Shortcuts.names[id] ?? id
        say(old.map { "Press a key to replace \(Shortcuts.text($0)) for \(name)" } ?? "Press a key for \(name)", cancels: true)
        table.reloadData()
    }

    private func say(_ words: String, uses: Bool = false, cancels: Bool = false) {
        message.stringValue = words
        message.toolTip = words
        useIt.isHidden = !uses
        cancelIt.isHidden = !cancels
        if let window = view.window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func rest(_ words: String = "Select a key to change it.") {
        waiting = nil
        wanted = nil
        say(words)
        table.reloadData()
    }

    /// Whether the key was meant for a shortcut.
    func took(_ event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            board.held = event.modifierFlags.intersection([.command, .option, .shift])
            return false
        }
        guard let (id, old) = waiting else {
            guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
            if event.modifierFlags.contains(.shift) { undos.redo() } else { undos.undo() }
            return true
        }
        if event.keyCode == 53 {
            rest()
            return true
        }
        guard let key = Shortcuts.key(event) else {
            say("That key can’t be a shortcut. Try another.", cancels: true)
            return true
        }
        let text = Shortcuts.text(key)
        if !Shortcuts.isUsable(key) {
            say("\(text) can’t be a shortcut. Try another.", cancels: true)
        } else if let item = Shortcuts.menuItem(key) {
            say("\(text) is used by the menu item \(item). Try another.", cancels: true)
        } else if let owner = Shortcuts.owner(key), owner != id {
            wanted = (id, old, key)
            waiting = nil
            say("\(text) is already used for \(Shortcuts.names[owner] ?? owner)", uses: true, cancels: true)
        } else {
            give(id, key, old)
        }
        return true
    }

    private func replace() { if let (id, old, key) = wanted { give(id, key, old) } }

    private func give(_ id: String, _ key: String, _ old: String?) {
        change("Change Shortcut") { Shortcuts.give(id, key, insteadOf: old) }
        rest("\(Shortcuts.text(key)) is now on \(Shortcuts.names[id] ?? id)")
    }

    private func change(_ name: String, _ act: () -> Void) {
        let before = Shortcuts.state
        act()
        undos.setActionName(name)
        restore(before)
        reload()
    }

    private func restore(_ before: Shortcuts.State) {
        undos.registerUndo(withTarget: self) { editor in
            let now = Shortcuts.state
            Shortcuts.state = before
            editor.restore(now)
            editor.reload()
            editor.rest()
        }
    }

    // MARK: The list

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { if case .heading = rows[row] { 30 } else { 34 } }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        switch rows[row] {
        case .heading(let title):
            let words = label(title, 12, .semibold, .secondaryLabelColor)
            words.setAccessibilityRole(.init(rawValue: "AXHeading"))
            cell.add(words)
            activate(words.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), words.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -5))
        case .action(let action):
            let id = action.id
            let name = Shortcuts.names[id] ?? id
            let is360 = id.hasPrefix("look") || id == "resetView"
            let words = stack(.horizontal, 6, [label(name)] + (is360 ? [label("Only for 360° videos", 11, .regular, .secondaryLabelColor)] : []))
            var chips: [NSView] = action.keys.map { key in
                let isWaiting = waiting?.id == id && waiting?.old == key
                let chip = LibrarySettings.push(isWaiting ? "Press a key" : Shortcuts.text(key)) { [weak self] _ in self?.wait(for: id, insteadOf: key) }
                chip.toolTip = "Change \(Shortcuts.text(key))"
                chip.setAccessibilityLabel("Change \(Shortcuts.spoken(key)) for \(name)")
                chip.menu = NSMenu([ActionItem("Remove \(Shortcuts.text(key))") { [weak self] in self?.remove(id, key) }])
                return chip
            }
            if waiting?.id == id, waiting?.old == nil { chips.append(label("Press a key", 12, .regular, .secondaryLabelColor)) }
            chips.append(IconButton("plus", "Add a key for \(name)", side: 24, points: 11) { [weak self] in self?.wait(for: id, insteadOf: nil) })
            weak var place: NSView?
            let more = IconButton("ellipsis", "More options for \(name)", side: 24, points: 11) { [weak self] in
                let reset = ActionItem("Reset to Default") {
                    self?.change("Reset Shortcut") { Shortcuts.reset(id) }
                    self?.rest("\(name) reset to default")
                }
                reset.isEnabled = action.isChanged
                guard let place else { return }
                NSMenu(action.keys.map { key in ActionItem("Remove \(Shortcuts.text(key))") { self?.remove(id, key) } } + (action.keys.isEmpty ? [] : [.separator()]) + [reset]).drop(from: place)
            }
            place = more
            chips.append(more)
            let line = stack(.horizontal, 5, chips)
            line.setHuggingPriority(.required, for: .horizontal)
            cell.add(words, line)
            activate(words.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10), words.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                     line.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4), line.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                     words.trailingAnchor.constraint(lessThanOrEqualTo: line.leadingAnchor, constant: -8))
        }
        return cell
    }

    private func remove(_ id: String, _ key: String) {
        change("Remove Shortcut") { Shortcuts.take(id, key) }
        rest("\(Shortcuts.text(key)) removed from \(Shortcuts.names[id] ?? id)")
    }
}

/// A keyboard on which the keys that do something are lit, with the modifiers that are held.
final class KeyboardView: NSView, NSViewToolTipOwner {
    /// What each key is called by the core, and how wide it is.
    private static let keys: [[(String, CGFloat)]] = [
        [("Oem3", 1), ("1", 1), ("2", 1), ("3", 1), ("4", 1), ("5", 1), ("6", 1), ("7", 1), ("8", 1), ("9", 1), ("0", 1), ("Minus", 1), ("Plus", 1), ("Backspace", 1.6)],
        [("", 1.6)] + "QWERTYUIOP".map { (String($0), 1) } + [("Oem4", 1), ("Oem6", 1), ("Oem5", 1)],
        [("", 1.8)] + "ASDFGHJKL".map { (String($0), 1) } + [("Oem1", 1), ("Oem7", 1), ("", 1.8)],
        [("⇧", 2.3)] + "ZXCVBNM".map { (String($0), 1) } + [("Comma", 1), ("Period", 1), ("Oem2", 1), ("⇧", 2.3)],
        [("", 1), ("", 1), ("⌥", 1), ("⌘", 1.3), ("Space", 4.7), ("⌘", 1.3), ("⌥", 1), ("Left", 0.82), ("Up", 0.82), ("Down", 0.82), ("Right", 0.84)],
    ]
    var held: NSEvent.ModifierFlags = [] { didSet { if held != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        size(nil, 140)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Keyboard")
        setAccessibilityHelp("Lights the keys that have an action. The list has them all.")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private var tips: [NSView.ToolTipTag: String] = [:]

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String { tips[tag] ?? "" }

    override func draw(_ dirtyRect: NSRect) {
        removeAllToolTips()
        tips = [:]
        let gap: CGFloat = 4
        let height = (bounds.height - gap * 4) / 5
        let prefix = (held.contains(.command) ? "Ctrl+" : "") + (held.contains(.option) ? "Alt+" : "") + (held.contains(.shift) ? "Shift+" : "")
        for (line, row) in Self.keys.enumerated() {
            let units = row.reduce(0) { $0 + $1.1 }
            let unit = (bounds.width - gap * CGFloat(row.count - 1)) / units
            var x: CGFloat = 0
            for (name, width) in row {
                let frame = NSRect(x: x, y: CGFloat(line) * (height + gap), width: unit * width, height: height)
                x += frame.width + gap
                let owner = name.isEmpty ? nil : Shortcuts.owner(prefix + name)
                let isHeld = name == "⌘" && held.contains(.command) || name == "⌥" && held.contains(.option) || name == "⇧" && held.contains(.shift)
                let isLit = owner != nil || isHeld
                (isLit ? NSColor.controlAccentColor : NSColor.quaternarySystemFill).setFill()
                NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
                let text = ["⌘", "⌥", "⇧", ""].contains(name) ? name : Shortcuts.text(name)
                let words = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: isLit ? NSColor.controlAccentColor.ink : NSColor.secondaryLabelColor])
                let size = words.size()
                words.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
                if let owner { tips[addToolTip(frame, owner: self, userData: nil)] = Shortcuts.names[owner] }
            }
        }
    }
}
