import AppKit

/// Speaks to mpv itself, for those who know it.
final class ConsoleWindow: NSViewController, NSComboBoxDataSource, NSTextFieldDelegate {
    static let window = ToolWindow("Advanced Console", size: NSSize(width: 620, height: 460), least: NSSize(width: 460, height: 320)) { ConsoleWindow() }
    static func show() { window.show() }

    private let property = NSComboBox()
    private let value = NSTextField()
    private let command = NSTextField()
    private let output = NSTextView()
    private var names: [String] = []
    private var past: [String] = []
    private var at = 0

    override func loadView() {
        view = NSView()
        let warning = label("Commands sent here go directly to the mpv engine. Use with care.", 12, .regular, .secondaryLabelColor)
        property.usesDataSource = true
        property.dataSource = self
        property.completes = true
        property.placeholderString = "Property, such as video-zoom"
        property.setAccessibilityLabel("Property")
        value.placeholderString = "Value"
        value.target = self
        value.action = #selector(set)
        value.setAccessibilityLabel("Value")
        command.placeholderString = "Command, such as seek 10"
        command.delegate = self
        command.setAccessibilityLabel("Command")
        for field in [value, command] { field.cell?.sendsActionOnEndEditing = false }
        let read = button("Read") { [weak self] in self?.read() }, set = button("Set") { [weak self] in self?.set() }, run = button("Run") { [weak self] in self?.run() }
        let first = stack(.horizontal, 8, [property, value, read, set]), second = stack(.horizontal, 8, [command, run])
        value.widthAnchor.constraint(equalTo: property.widthAnchor, multiplier: 0.8).isActive = true
        output.isEditable = false
        output.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        output.textColor = .labelColor
        output.textContainerInset = NSSize(width: 6, height: 8)
        output.isVerticallyResizable = true
        output.autoresizingMask = .width
        output.setAccessibilityLabel("Output")
        let scroll = NSScrollView()
        scroll.documentView = output
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let show = button("Show List") {}
        show.target = self
        show.action = #selector(showLists)
        let clear = button("Clear") { [weak self] in self?.output.string = "" }
        let copy = button("Copy") { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(self?.output.string ?? "", forType: .string)
        }
        let foot = stack(.horizontal, 8, [show, NSView(), clear, copy])
        let column = stack(.vertical, 10, [warning, first, second, scroll, foot])
        view.add(column)
        column.fill(view, 16)
        for row in [first, second, scroll, foot] { row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        names = (Player.shared.engine?.call("get", ["name": "property-list"]) as? String).map(Self.list) ?? []
    }

    private func button(_ title: String, _ run: @escaping () -> Void) -> NSButton {
        let button = ActionButton(title: title, image: nil, handler: run)
        button.bezelStyle = .push
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    /// mpv gives a list of names either as JSON or with commas between them.
    private static func list(_ text: String) -> [String] {
        let all = Core.object(Data(text.utf8)) as? [Any]
        let names = all?.compactMap { $0 as? String ?? ($0 as? JSON)?["name"] as? String }
        return (names ?? text.split(separator: ",").map(String.init)).sorted()
    }

    private func say(_ text: String) {
        output.textStorage?.append(NSAttributedString(string: text + "\n", attributes: [.font: output.font!, .foregroundColor: NSColor.labelColor]))
        output.scrollToEndOfDocument(nil)
    }

    func read() {
        let name = property.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let found = Player.shared.engine?.call("get", ["name": name]) as? String
        if let found { value.stringValue = found }
        say("\(name) = \(found ?? "(nothing)")")
    }

    @objc func set() {
        let name = property.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let engine = Player.shared.engine else { return }
        do {
            try engine.demand("set", ["name": name, "value": value.stringValue])
            say("\(name) → \(value.stringValue)")
        } catch { say("\(name): \(error.localizedDescription)") }
    }

    func run() {
        let line = command.stringValue.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, let engine = Player.shared.engine else { return }
        past.removeAll { $0 == line }
        past.append(line)
        at = past.count
        do {
            try engine.demand("commandLine", ["line": line])
            say("> \(line)")
            command.stringValue = ""
        } catch { say("> \(line)\n  \(error.localizedDescription)") }
    }

    func run(_ line: String) { command.stringValue = line; run() }
    var said: String { output.string }

    @objc private func showLists(_ sender: NSButton) {
        let show = { [weak self] (title: String, name: String) in
            ActionItem(title) {
                let text = Player.shared.engine?.call("get", ["name": name]) as? String ?? ""
                self?.say("\(title):\n" + Self.list(text).joined(separator: "\n"))
            }
        }
        NSMenu([show("Properties", "property-list"), show("Commands", "command-list"), show("Options", "options")]).drop(from: sender)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === command else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): run()
        case #selector(NSResponder.moveUp(_:)) where at > 0: at -= 1; command.stringValue = past[at]
        case #selector(NSResponder.moveDown(_:)) where at < past.count: at += 1; command.stringValue = at < past.count ? past[at] : ""
        default: return false
        }
        return true
    }

    // MARK: The names of properties

    func numberOfItems(in comboBox: NSComboBox) -> Int { names.count }
    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? { names[index] }
    func comboBox(_ comboBox: NSComboBox, indexOfItemWithStringValue string: String) -> Int { names.firstIndex(of: string) ?? NSNotFound }
    func comboBox(_ comboBox: NSComboBox, completedString string: String) -> String? { names.first { $0.hasPrefix(string) } }
}
