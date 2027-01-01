import AppKit

/// Where a setting is kept: `lyrics:` names one of the lyrics extension, and the rest are the core's own.
@MainActor
enum SettingsStore {
    private static let lyrics = "lyrics:"

    /// The extension's own, as they are and as they come. Empty without it.
    private static func kept(_ which: String) -> JSON { (Extensions.shared.ask("lyrics.settings.get") as? JSON)?[which] as? JSON ?? [:] }

    static func value(_ key: String) -> Any? {
        key.hasPrefix(lyrics) ? kept("values")[String(key.dropFirst(lyrics.count))] : Settings.shared.value(key)
    }

    static func set(_ key: String, _ value: Any) {
        if key.hasPrefix(lyrics) { Extensions.shared.ask("lyrics.settings.set", [String(key.dropFirst(lyrics.count)): value]) } else { Settings.shared.set(key, value) }
    }

    static func bool(_ key: String) -> Bool { value(key) as? Bool ?? false }
    static func int(_ key: String) -> Int { (value(key) as? NSNumber)?.intValue ?? 0 }
    static func string(_ key: String) -> String { value(key) as? String ?? "" }
    static func isLyrics(_ key: String) -> Bool { key.hasPrefix(lyrics) }

    /// Whether the listener has changed it.
    static func isChanged(_ key: String) -> Bool {
        let usual = isLyrics(key) ? kept("usual")[String(key.dropFirst(lyrics.count))] : Settings.shared.usual(key)
        let now = value(key)
        if now == nil || now is NSNull { return !(usual == nil || usual is NSNull) }
        return (now as? NSObject) != (usual as? NSObject)
    }

    /// Puts these back, and leaves the rest as they are.
    static func reset(_ keys: [String]) {
        let changed = Set(keys).filter(isChanged)
        for key in changed where !isLyrics(key) { Settings.shared.remove(key) }
        let words = changed.filter(isLyrics).map { String($0.dropFirst(lyrics.count)) }
        if !words.isEmpty { Extensions.shared.ask("lyrics.settings.reset", ["keys": words]) }
    }
}

/// One line of a pane: its words on the left, and what changes it on the right or underneath.
@MainActor
struct SettingsRow {
    /// A control, and how it is made to show what the setting is now.
    typealias Made = (view: NSView, sync: () -> Void)

    let title: String
    var details = ""
    var keys: [String] = []
    /// More words that find it: the names of its choices.
    var words = ""
    var isWide = false
    /// The page that a click anywhere on it opens.
    var page: SettingsPane?
    var isEnabled: () -> Bool = { true }
    var isShown: () -> Bool = { true }
    let make: () -> Made

    func when(_ key: String) -> SettingsRow { when { SettingsStore.bool(key) } }

    /// Dimmed while what it belongs to is off.
    func when(_ test: @escaping () -> Bool) -> SettingsRow {
        var row = self
        let before = isEnabled
        row.isEnabled = { before() && test() }
        return row
    }

    func shown(_ test: @escaping () -> Bool) -> SettingsRow {
        var row = self
        row.isShown = test
        return row
    }

    // MARK: Kinds

    static func toggle(_ key: String, _ title: String, _ details: String = "") -> SettingsRow {
        SettingsRow(title: title, details: details, keys: [key]) {
            let made = NSSwitch()
            made.controlSize = .small
            made.act { [unowned made] in SettingsStore.set(key, made.state == .on) }
            return (made, { made.state = SettingsStore.bool(key) ? .on : .off })
        }
    }

    static func choice(_ key: String, _ title: String, _ choices: [(String, String)]) -> SettingsRow { choice(key, title, "", choices) }

    static func choice(_ key: String, _ title: String, _ details: String, _ choices: [(String, String)]) -> SettingsRow {
        pick(key, title, details, choices, read: { SettingsStore.string(key) }, write: { $0 })
    }

    /// A number out of a list. One that is not in it, set on another machine, joins it as `named` says it.
    static func number(_ key: String, _ title: String, _ choices: [Int], _ named: @escaping (Int) -> String) -> SettingsRow { number(key, title, "", choices, named) }

    static func number(_ key: String, _ title: String, _ details: String, _ choices: [Int], _ named: @escaping (Int) -> String) -> SettingsRow {
        pick(key, title, details, choices.map { (String($0), named($0)) }, read: { String(SettingsStore.int(key)) }, write: { Int($0) ?? 0 },
             other: { named(Int($0) ?? 0) })
    }

    private static func pick(_ key: String, _ title: String, _ details: String, _ choices: [(String, String)], read: @escaping () -> String,
                             write: @escaping (String) -> Any, other: ((String) -> String)? = nil) -> SettingsRow {
        SettingsRow(title: title, details: details, keys: [key], words: choices.map(\.1).joined(separator: " ")) {
            let made = NSPopUpButton()
            made.act { [unowned made] in if let chosen = made.selectedItem?.representedObject as? String { SettingsStore.set(key, write(chosen)) } }
            return (made, {
                let now = read()
                var all = choices
                if let other, !all.contains(where: { $0.0 == now }) { all.append((now, other(now))) }
                if made.itemArray.map({ $0.representedObject as? String }) != all.map(\.0) { made.fill(all) }
                made.selectItem(at: all.firstIndex { $0.0.lowercased() == now.lowercased() } ?? -1)
            })
        }
    }

    static func slider(_ key: String, _ title: String, _ range: ClosedRange<Int>, step: Int = 1, _ named: @escaping (Int) -> String) -> SettingsRow {
        slider(key, title, "", range, step: step, named)
    }

    static func slider(_ key: String, _ title: String, _ details: String, _ range: ClosedRange<Int>, step: Int = 1, _ named: @escaping (Int) -> String) -> SettingsRow {
        SettingsRow(title: title, details: details, keys: [key]) {
            let made = NSSlider(value: 0, minValue: Double(range.lowerBound), maxValue: Double(range.upperBound), target: nil, action: nil)
            made.size(170, nil)
            let words = label("", 12, .regular, .secondaryLabelColor)
            words.font = Typeface.digits(12, .regular)
            words.alignment = .right
            words.size(72, nil)
            let show = { [unowned made] (value: Int) in
                words.stringValue = named(value)
                made.setAccessibilityValueDescription(named(value))
            }
            made.act { [unowned made] in
                let value = Int((made.doubleValue / Double(step)).rounded()) * step
                show(value)
                if value != SettingsStore.int(key) { SettingsStore.set(key, value) }
            }
            return (stack(.horizontal, 8, [made, words]), {
                let value = SettingsStore.int(key)
                show(value)
                if Int((made.doubleValue / Double(step)).rounded()) * step != value { made.integerValue = value }
            })
        }
    }

    static func colour(_ key: String, _ title: String, _ details: String = "") -> SettingsRow {
        SettingsRow(title: title, details: details, keys: [key], words: "colour color") {
            let made = NSColorWell(style: .default)
            made.supportsAlpha = false
            made.size(44, 24)
            made.act { [unowned made] in SettingsStore.set(key, made.color.hex) }
            return (made, {
                let now = NSColor(hex: SettingsStore.string(key)) ?? .white
                if made.color.hex != now.hex { made.color = now }
            })
        }
    }

    /// One of the usual colours by its name, or any other from the well beside it.
    static func namedColour(_ key: String, _ title: String) -> SettingsRow {
        let known = [("#FFFFFF", "White"), ("#FFFF00", "Yellow"), ("#000000", "Black"), ("#808080", "Grey"), ("#FF0000", "Red"), ("#0000FF", "Blue")]
        let own = "Custom"
        return SettingsRow(title: title, keys: [key], words: "colour color " + known.map(\.1).joined(separator: " ")) {
            let well = NSColorWell(style: .default)
            well.supportsAlpha = false
            well.size(44, 24)
            well.setAccessibilityLabel("\(title), custom")
            well.act { [unowned well] in SettingsStore.set(key, well.color.hex) }
            let popUp = NSPopUpButton()
            popUp.fill(known + [(own, own)])
            for item in popUp.itemArray.dropLast() { item.image = dot(NSColor(hex: item.representedObject as? String ?? "") ?? .white) }
            popUp.setAccessibilityLabel(title)
            // White stays white until another colour is picked, though “Custom” was chosen.
            var isOwn = false
            let show = { [unowned popUp, unowned well] in
                let now = SettingsStore.string(key).uppercased()
                let place = known.firstIndex { $0.0 == now }
                if place == nil { isOwn = true }
                popUp.selectItem(at: isOwn ? known.count : place ?? 0)
                well.isHidden = !isOwn
                let colour = NSColor(hex: now) ?? .white
                if well.color.hex != colour.hex { well.color = colour }
            }
            popUp.act { [unowned popUp] in
                let chosen = popUp.selectedItem?.representedObject as? String ?? own
                isOwn = chosen == own
                if !isOwn { SettingsStore.set(key, chosen) }
                show()
            }
            return (stack(.horizontal, 8, [well, popUp]), show)
        }
    }

    private static func dot(_ colour: NSColor) -> NSImage {
        // Wider than the dot, or the name would touch it.
        NSImage(size: NSSize(width: 16, height: 12), flipped: false) { _ in
            let shape = NSBezierPath(ovalIn: NSRect(x: 0.5, y: 0.5, width: 11, height: 11))
            colour.setFill()
            shape.fill()
            NSColor.tertiaryLabelColor.setStroke()
            shape.stroke()
            return true
        }
    }

    /// The families that are installed, each in its own letters. The blank one is `usual`.
    static func font(_ key: String, _ title: String, _ details: String = "", usual: String) -> SettingsRow {
        SettingsRow(title: title, details: details, keys: [key], words: "font typeface family") {
            let made = NSPopUpButton()
            made.size(190, nil)
            (made.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
            made.act { [unowned made] in SettingsStore.set(key, made.selectedItem?.representedObject as? String ?? "") }
            return (made, {
                let now = SettingsStore.string(key)
                let installed = Fonts.families
                let missing = now.isEmpty || installed.contains(now) ? [] : [(now, now)]
                if made.numberOfItems != installed.count + missing.count + 2 {
                    made.fill([("", usual)] + missing + installed.map { ($0, $0) })
                    for item in made.itemArray.dropFirst() {
                        guard let family = item.representedObject as? String, let face = Typeface.font(family, 13, .regular) else { continue }
                        item.attributedTitle = NSAttributedString(string: family, attributes: [.font: face])
                    }
                    made.menu?.insertItem(.separator(), at: 1)
                }
                made.selectItem(at: max(made.indexOfItem(withRepresentedObject: now), 0))
            })
        }
    }

    static func button(_ title: String, _ name: String, said: (() -> String)? = nil, _ act: @escaping (NSButton) -> Void) -> SettingsRow {
        button(title, "", name, said: said, act)
    }

    static func button(_ title: String, _ details: String, _ name: String, isDestructive: Bool = false, said: (() -> String)? = nil, _ act: @escaping (NSButton) -> Void) -> SettingsRow {
        SettingsRow(title: title, details: details, words: name) {
            weak var itself: ActionButton?
            let made = ActionButton(title: name, image: nil) { if let itself { act(itself) } }
            itself = made
            made.bezelStyle = .push
            made.hasDestructiveAction = isDestructive
            made.setAccessibilityLabel(name == title ? name : "\(name), \(title)")
            guard let said else { return (made, {}) }
            let words = label("", 12, .regular, .secondaryLabelColor)
            return (stack(.horizontal, 8, [words, made]), { words.stringValue = said() })
        }
    }

    /// Only there once a part of the app can do it.
    static func command(_ id: String, _ title: String, _ details: String, _ name: String) -> SettingsRow {
        button(title, details, name) { _ in Commands.run(id) }.shown { Commands.all[id] != nil }.when { Commands.all[id]?.isAvailable() ?? false }
    }

    /// Opens a page of more settings.
    static func page(_ pane: SettingsPane, _ details: String) -> SettingsRow {
        let words = pane.title.prefix(1) + pane.title.dropFirst().lowercased()
        var row = SettingsRow(title: pane == .onlineInfo ? "Artwork and info from the internet" : String(words), details: details) {
            weak var itself: NSView?
            let made = ActionButton(title: "", image: symbol("chevron.right", 11, .semibold)) { itself?.openSettings(pane) }
            itself = made
            made.isBordered = false
            made.contentTintColor = .tertiaryLabelColor
            made.setAccessibilityLabel("Open \(pane.title)")
            return (made, {})
        }
        row.page = pane
        return row
    }

    /// A view of its own, under the title if it has one.
    static func wide(_ title: String, _ details: String = "", keys: [String] = [], words: String = "", _ make: @escaping () -> Made) -> SettingsRow {
        SettingsRow(title: title, details: details, keys: keys, words: words, isWide: true, make: make)
    }
}

/// Rows in one box, under a heading.
@MainActor
struct SettingsGroup {
    let title: String
    var note = ""
    let rows: [SettingsRow]

    init(_ title: String, note: String = "", _ rows: [SettingsRow]) {
        self.title = title
        self.note = note
        self.rows = rows
    }
}

@MainActor
enum Fonts {
    static let families = (try? Core.call("fonts.families")).flatMap(Core.object) as? [String] ?? []

    static func weights(_ family: String) -> [(String, Int)] {
        let found = (try? Core.call("fonts.weights", ["family": family])).flatMap(Core.object) as? [JSON] ?? []
        return found.compactMap { one in (one["name"] as? String).map { ($0, (one["weight"] as? NSNumber)?.intValue ?? 400) } }
    }
}

private var handlerKey = 0

extension NSControl {
    private final class Handler: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    func act(_ run: @escaping () -> Void) {
        let handler = Handler(run)
        objc_setAssociatedObject(self, &handlerKey, handler, .OBJC_ASSOCIATION_RETAIN)
        target = handler
        action = #selector(Handler.fire)
    }
}

extension NSPopUpButton {
    /// Items by what they stand for and what they are called.
    func fill(_ items: [(String, String)]) {
        removeAllItems()
        for (value, name) in items {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = value
            menu?.addItem(item)
        }
    }
}

/// A row as it is drawn.
final class SettingsRowView: NSView {
    let row: SettingsRow
    private let made: SettingsRow.Made
    private let words: NSStackView
    private let glow = FillView()
    private(set) var isUsable = true

    /// `narrow` puts what does not fit beside its words under them.
    init(_ row: SettingsRow, narrow: Bool = false) {
        self.row = row
        made = row.make()
        let title = label(row.title)
        title.lineBreakMode = .byWordWrapping
        title.maximumNumberOfLines = 2
        let details = label(row.details, 11, .regular, .secondaryLabelColor)
        details.lineBreakMode = .byWordWrapping
        details.maximumNumberOfLines = 0
        details.isHidden = row.details.isEmpty
        title.isHidden = row.title.isEmpty
        words = stack(.vertical, 2, [title, details])
        words.setHuggingPriority(.init(1), for: .horizontal)
        words.isHidden = row.title.isEmpty && row.details.isEmpty
        super.init(frame: .zero)
        let control = made.view
        glow.colour = nil
        glow.corners = 6
        add(glow, words, control)
        glow.fill(self, 3)
        activate(words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), heightAnchor.constraint(greaterThanOrEqualToConstant: 38))
        if row.isWide {
            activate(words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), words.topAnchor.constraint(equalTo: topAnchor, constant: 9),
                     control.topAnchor.constraint(equalTo: words.isHidden ? topAnchor : words.bottomAnchor, constant: words.isHidden ? 10 : 8),
                     control.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                     control.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10))
        } else if narrow, control.fittingSize.width > 110 {
            activate(words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), words.topAnchor.constraint(equalTo: topAnchor, constant: 9),
                     control.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 6), control.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                     control.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12), control.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10))
        } else {
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            activate(words.centerYAnchor.constraint(equalTo: centerYAnchor), words.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
                     control.leadingAnchor.constraint(equalTo: words.trailingAnchor, constant: 16), control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                     control.centerYAnchor.constraint(equalTo: centerYAnchor), control.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6))
        }
        if !row.isWide {
            // The words are beside the control, so it says them itself.
            for part in [control] + control.subviews where part is NSControl && !(part is NSTextField) && part.accessibilityLabel()?.isEmpty != false {
                part.setAccessibilityLabel(row.title)
                part.setAccessibilityHelp(row.details)
            }
        }
        sync()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Whether it came or went.
    @discardableResult
    func sync() -> Bool {
        made.sync()
        isUsable = row.isEnabled()
        Self.enable(made.view, isUsable)
        words.alphaValue = isUsable ? 1 : 0.4
        let hides = !row.isShown()
        defer { isHidden = hides }
        return hides != isHidden
    }

    private static func enable(_ view: NSView, _ isOn: Bool) {
        if let control = view as? NSControl, !(control is NSTableView) {
            if let field = control as? NSTextField { field.alphaValue = isOn ? 1 : 0.4 } else { control.isEnabled = isOn }
        }
        // Lists see to their own buttons.
        if view is SelfRuled { return }
        view.subviews.forEach { enable($0, isOn) }
    }

    /// A row that opens a page is a button all over.
    override func mouseDown(with event: NSEvent) {
        guard row.page != nil else { return super.mouseDown(with: event) }
        glow.colour = .quaternarySystemFill
    }

    override func mouseUp(with event: NSEvent) {
        guard let page = row.page else { return super.mouseUp(with: event) }
        glow.colour = nil
        if bounds.contains(convert(event.locationInWindow, from: nil)) { openSettings(page) }
    }

    /// Shows which one was looked for.
    func point() {
        glow.colour = .controlAccentColor.withAlphaComponent(0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.glow.colour = nil }
        window?.recalculateKeyViewLoop()
    }
}

/// What shows a pane, and the pages in it.
@MainActor
protocol SettingsHost: AnyObject { func show(_ pane: SettingsPane, row: String?) }

extension NSView {
    /// Has the settings around this show a page.
    func openSettings(_ pane: SettingsPane) {
        var next = nextResponder
        while let now = next {
            if let host = now as? SettingsHost { return host.show(pane, row: nil) }
            next = now.nextResponder
        }
    }
}

/// A view in a row that says itself which of its buttons can be used.
protocol SelfRuled: NSView {}

/// A pane: groups in boxes, one under another.
final class SettingsForm: NSViewController {
    private let groups: [SettingsGroup]
    private let footer: NSView?
    /// What is left free at its sides, which is little in the side panel.
    private let margin: CGFloat
    private let scroll = NSScrollView()
    private let page = FlippedView()
    /// How tall it is with everything in view, and who is told when that changes.
    var height: CGFloat { view.layoutSubtreeIfNeeded(); return page.frame.height }
    var resized: (() -> Void)?
    private var rows: [SettingsRowView] = []
    private var lines: [(line: NSView, row: SettingsRowView)] = []
    private var boxes: [(views: [NSView], rows: [SettingsRowView])] = []
    /// The buttons that put a group back, which are only there once something in it was changed.
    private var resets: [(button: NSButton, keys: [String])] = []
    private var headings: [String: NSView] = [:]
    private var observers: [Any] = []
    private var isDue = false

    init(_ groups: [SettingsGroup], footer: NSView? = nil, margin: CGFloat = 20) {
        self.groups = groups
        self.margin = margin
        self.footer = footer
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func loadView() {
        let column = stack(.vertical, 8, [])
        for group in groups { add(group, to: column) }
        if let footer {
            column.addArrangedSubview(footer)
            footer.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        page.add(column)
        scroll.documentView = page
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        page.translatesAutoresizingMaskIntoConstraints = false
        let wide = column.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -margin * 2)
        wide.priority = .defaultHigh
        activate(page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), page.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
                 page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), column.topAnchor.constraint(equalTo: page.topAnchor, constant: 12),
                 column.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -24), column.centerXAnchor.constraint(equalTo: page.centerXAnchor),
                 column.widthAnchor.constraint(lessThanOrEqualToConstant: 680), wide)
        view = scroll
        for name in [Notification.Name.settingChanged, .libraryChanged, .recentChanged, .placesChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        page.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: page, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resized?() }
        })
        sync()
    }

    private func add(_ group: SettingsGroup, to column: NSStackView) {
        guard !group.rows.isEmpty else { return }
        var parts: [NSView] = []
        if !group.title.isEmpty {
            let heading = label(group.title, 13, .semibold)
            heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
            let holder = NSView()
            let above: CGFloat = column.arrangedSubviews.isEmpty ? 0 : 12
            holder.add(heading)
            activate(heading.topAnchor.constraint(equalTo: holder.topAnchor, constant: above), heading.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                     heading.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 12), holder.heightAnchor.constraint(greaterThanOrEqualToConstant: above + 20))
            let keys = group.rows.flatMap(\.keys)
            if !keys.isEmpty {
                let button = IconButton("arrow.counterclockwise", "Reset \(group.title.lowercased())", side: 20, points: 11) { SettingsReset.ask(group) }
                button.refusesFirstResponder = false
                button.tint = .secondaryLabelColor
                holder.add(button)
                activate(button.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -10), button.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
                         heading.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -8))
                resets.append((button, keys))
            }
            column.addArrangedSubview(holder)
            holder.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            parts.append(holder)
            headings[group.title] = holder
        }
        let box = SettingsBox()
        let inside = stack(.vertical, 0, [])
        box.add(inside)
        inside.fill(box)
        var made: [SettingsRowView] = []
        for row in group.rows {
            let view = SettingsRowView(row, narrow: margin < 20)
            if !made.isEmpty {
                let line = FillView(.separatorColor)
                let holder = NSView()
                holder.add(line)
                holder.size(nil, 1)
                activate(line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 12), line.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -12),
                         line.topAnchor.constraint(equalTo: holder.topAnchor), line.heightAnchor.constraint(equalToConstant: 1))
                inside.addArrangedSubview(holder)
                holder.widthAnchor.constraint(equalTo: inside.widthAnchor).isActive = true
                lines.append((holder, view))
            }
            inside.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: inside.widthAnchor).isActive = true
            made.append(view)
        }
        column.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        parts.append(box)
        if !group.note.isEmpty {
            let note = NSTextField(wrappingLabelWithString: group.note)
            note.font = Typeface.font(11)
            note.textColor = .secondaryLabelColor
            note.isSelectable = false
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let holder = stack(.vertical, 0, [note])
            holder.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
            column.addArrangedSubview(holder)
            holder.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            parts.append(holder)
        }
        rows += made
        boxes.append((parts, made))
    }

    /// Many settings change together when they are reset.
    private func refresh() {
        guard !isDue else { return }
        isDue = true
        DispatchQueue.main.async { [weak self] in
            self?.isDue = false
            self?.sync()
        }
    }

    func sync() {
        rows.forEach { $0.sync() }
        for (button, keys) in resets { button.isHidden = !keys.contains(where: SettingsStore.isChanged) }
        for (views, rows) in boxes {
            let isEmpty = rows.allSatisfy(\.isHidden)
            views.forEach { $0.isHidden = isEmpty }
            // A line stands before each row that has one shown above it.
            var isFirst = true
            for row in rows {
                lines.first { $0.row === row }?.line.isHidden = row.isHidden || isFirst
                if !row.isHidden { isFirst = false }
            }
        }
    }

    func reveal(_ title: String) {
        view.layoutSubtreeIfNeeded()
        guard let row = rows.first(where: { $0.row.title == title && !$0.isHidden }) else {
            guard let heading = headings[title] else { return }
            let top = min(heading.convert(heading.bounds, to: page).minY, max(page.frame.height - scroll.contentView.bounds.height, 0))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: top - scroll.contentInsets.top))
            return scroll.reflectScrolledClipView(scroll.contentView)
        }
        let frame = row.convert(row.bounds, to: page)
        let room = scroll.contentView.bounds.height
        let top = min(max(frame.midY - room / 2, -scroll.contentInsets.top), max(page.frame.height - room, -scroll.contentInsets.top))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(scroll.contentView)
        row.point()
    }
}

/// The box around a group, as in System Settings.
final class SettingsBox: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.quinarySystemFill.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? NSColor.labelColor.cgColor : NSColor.separatorColor.withAlphaComponent(0.06).cgColor
    }
}
