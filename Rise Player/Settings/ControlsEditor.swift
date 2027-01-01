import AppKit

/// The sheet on which the playback buttons are put where the listener wants them: on the bar in little, or in the list of a part of it.
final class ControlsEditor: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    typealias Section = TransportLayout.Section

    /// Over the window it is asked for in: that of the settings, or the one with the bar, which changes under it.
    static func show(over window: NSWindow? = nil) {
        let settings = SettingsWindow.window
        guard let window = window ?? (settings?.isKeyWindow == true ? settings : nil) ?? RootViewController.current?.view.window ?? settings, window.attachedSheet == nil else { return }
        window.contentViewController?.presentAsSheet(ControlsEditor())
    }

    static let dragged = NSPasteboard.PasteboardType("studio.rayne.rise.player.control")
    private var layout = TransportLayout.current
    private(set) var section = Section.left
    private let preset = NSSegmentedControl(labels: ["Default", "Custom"], trackingMode: .selectOne, target: nil, action: nil)
    private let preview = ControlsPreview()
    private let tabs = DropTabs("Parts of the playback bar", fills: true)
    private let table = ArrangingTable("Controls", ControlsEditor.dragged, height: 42)
    private let nothing = label("Nothing here yet. Drag a button onto this tab.", 13, .regular, .secondaryLabelColor)
    private let elapsed = label("1:24", 11, .regular, .secondaryLabelColor), total = label("3:45", 11, .regular, .secondaryLabelColor)
    private var undone: UndoBar!
    private var observer: Any?
    private let undos = UndoManager()
    override var undoManager: UndoManager? { undos }

    private static let keys = ["Player.TransportPreset", "Player.TransportLayout", "Player.TimeOnSeekBar", "Player.ShuffleRepeatInQueue"]

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }

    override func loadView() {
        view = ArrangingView(undos) { [weak self] in self?.dismiss(nil) }
        view.size(660, 640)
        preset.setAccessibilityLabel("Layout")
        preset.target = self
        preset.action = #selector(changePreset)
        undone = UndoBar { [weak self] in self?.undos.undo() }

        let track = FillView(.tertiaryLabelColor, corners: 2), played = FillView(.controlAccentColor, corners: 2)
        track.add(played)
        track.size(nil, 4)
        activate(played.leadingAnchor.constraint(equalTo: track.leadingAnchor), played.topAnchor.constraint(equalTo: track.topAnchor), played.bottomAnchor.constraint(equalTo: track.bottomAnchor), played.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: 0.37))
        for time in [elapsed, total] { time.setContentCompressionResistancePriority(.required, for: .horizontal); time.setContentHuggingPriority(.required, for: .horizontal) }
        let line = stack(.horizontal, 8, [elapsed, track, total])
        preview.size(nil, 44)
        let card = SettingsBox(), top = stack(.horizontal, 8, [label("Preview", 12, .semibold, .secondaryLabelColor), NSView(), preset])
        let looks = stack(.vertical, 12, [top, line, preview])
        card.add(looks)
        looks.fill(card, 12)
        for part in looks.arrangedSubviews { part.widthAnchor.constraint(equalTo: looks.widthAnchor).isActive = true }

        preview.pick = { [weak self] control, section in self?.open(section, choosing: control) }
        preview.openSection = { [weak self] section in self?.open(section) }
        preview.drop = { [weak self] control, section, place in
            self?.move(control, to: section, at: place)
            self?.open(section, choosing: control)
        }
        tabs.picked = { [weak self] index in self?.open(Section.allCases[index]) }
        tabs.accepts = { [weak self] index, info in self?.control(info).map { self?.layout.shown(Section.allCases[index]).contains($0) == false } ?? false }
        tabs.dropped = { [weak self] index, info in
            guard let self, let control = control(info) else { return false }
            move(control, to: Section.allCases[index], at: .max >> 1)
            return true
        }

        table.dataSource = self
        table.delegate = self
        table.menuFor = { [weak self] row in self?.menu(row) }
        table.open = { [weak self] row in if let self, let menu = menu(row) { menu.popUp(positioning: nil, at: NSPoint(x: 20, y: table.rect(ofRow: row).maxY), in: table) } }
        table.nudge = { [weak self] row, by in self?.nudge(row, by) }
        let scroll = table.framed(), box = SettingsBox()
        box.add(scroll, nothing)
        scroll.fill(box, 2)
        activate(nothing.centerXAnchor.constraint(equalTo: box.centerXAnchor), nothing.centerYAnchor.constraint(equalTo: box.centerYAnchor))

        let reset = ActionButton(title: "Reset…", image: nil) { [weak self] in self?.askReset() }
        reset.bezelStyle = .push
        let done = ActionButton(title: "Done", image: nil) { [weak self] in self?.dismiss(nil) }
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        for button in [reset, done] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true }
        let heading = label("Playback Buttons", 15, .semibold), hint = label("Drag buttons to move them. Any that don’t fit go in the More menu.", 12, .regular, .secondaryLabelColor)
        let settings = stack(.horizontal, 20, [SettingBox.explained("Show times beside the seek bar", "Player.TimeOnSeekBar", "Time played on the left, total on the right"),
                                               SettingBox.explained("Keep shuffle and repeat in the queue", "Player.ShuffleRepeatInQueue", "Turn off to put them on the bar")])
        let bottom = stack(.horizontal, 12, [reset, undone, done])
        let all = stack(.vertical, 12, [heading, hint, card, tabs, box, settings, bottom])
        all.setCustomSpacing(4, after: heading)
        view.add(all)
        all.fill(view, 20)
        for part in [card, tabs, box, bottom] as [NSView] { part.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        box.setContentHuggingPriority(.init(1), for: .vertical)
        observer = NotificationCenter.default.addObserver(forName: .settingChanged, object: nil, queue: .main) { [weak self] note in
            let key = note.object as? String ?? ""
            MainActor.assumeIsolated { if Self.keys.contains(key) { self?.reload() } }
        }
        reload()
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
    }

    // MARK: What it shows

    private func reload() {
        let chosen = self.chosen
        layout = .current
        preset.selectedSegment = TransportLayout.isCustom ? 1 : 0
        preview.arrangement = layout
        tabs.show(Section.allCases.map { ($0.title, layout.shown($0).count) }, selected: Section.allCases.firstIndex(of: section) ?? 0)
        for time in [elapsed, total] { time.isHidden = !Settings.shared.bool("Player.TimeOnSeekBar") }
        table.reloadData()
        nothing.isHidden = !layout.shown(section).isEmpty
        choose(chosen)
    }

    private var chosen: String? {
        let controls = layout.shown(section)
        return controls.indices.contains(table.selectedRow) ? controls[table.selectedRow] : nil
    }

    private func choose(_ control: String?) {
        guard let row = control.flatMap({ layout.shown(section).firstIndex(of: $0) }) else { return table.deselectAll(nil) }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// Has the list be of another part of the bar.
    func open(_ section: Section, choosing control: String? = nil) {
        self.section = section
        preview.section = section
        reload()
        choose(control)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { preview.chosen = chosen.map { ($0, section) } }

    // MARK: Changing it

    /// Any move makes the layout the listener's own.
    func move(_ control: String, to section: Section, at place: Int) {
        let name = TransportLayout.controls[control]?.name ?? control, isHere = layout.shown(section).contains(control)
        var moved = layout
        moved.move(control, to: section, at: place)
        guard moved != layout else { return }
        change("Move \(name)") { moved.save() }
        undone.show(isHere ? "\(name) moved" : "\(name) moved to \(section.title)")
        if section == self.section { choose(control) }
    }

    /// The menu keeps an order of its own.
    private func nudge(_ row: Int, _ by: Int) {
        let controls = layout.shown(section)
        guard section != .overflow, controls.indices.contains(row), controls.indices.contains(row + by) else { return NSSound.beep() }
        move(controls[row], to: section, at: row + by)
    }

    @objc private func changePreset() {
        let wantsOwn = preset.selectedSegment == 1
        guard wantsOwn != TransportLayout.isCustom else { return }
        change("Change Layout") { TransportLayout.useCustom(wantsOwn) }
        undone.show(nil)
    }

    private func change(_ name: String, _ act: () -> Void) {
        let before = TransportLayout.state
        act()
        restore(before)
        undos.setActionName(name)
        reload()
    }

    private func restore(_ before: TransportLayout.State) {
        undos.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                let now = TransportLayout.state
                TransportLayout.state = before
                editor.restore(now)
                editor.undone.show(nil)
                editor.reload()
            }
        }
    }

    private func askReset() {
        SettingsReset.ask("Reset Playback Buttons?", "Every option here goes back to its default. You can’t undo this.", over: view.window) { [weak self] in self?.reset() }
    }

    func reset() {
        SettingsReset.reset(Self.keys)
        undos.removeAllActions()
        undone.show(nil)
        reload()
    }

    /// The way without dragging.
    func menu(_ row: Int) -> NSMenu? {
        let controls = layout.shown(section)
        guard controls.indices.contains(row) else { return nil }
        let control = controls[row], here = section
        let step = section == .overflow ? [] : [
            ActionItem("Move Up", Icon.up) { [weak self] in self?.move(control, to: here, at: row - 1) }.enabled(row > 0),
            ActionItem("Move Down", Icon.down) { [weak self] in self?.move(control, to: here, at: row + 1) }.enabled(row < controls.count - 1), .separator(),
        ]
        return .brief(step + Section.allCases.filter { $0 != here }.map { other in
            ActionItem("Move to \(other.title)") { [weak self] in self?.move(control, to: other, at: .max >> 1) }
        })
    }

    // MARK: The list

    private func control(_ info: NSDraggingInfo) -> String? { info.draggingPasteboard.string(forType: Self.dragged) }

    func numberOfRows(in tableView: NSTableView) -> Int { layout.shown(section).count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = layout.shown(section)[row], known = TransportLayout.controls[id], name = known?.name ?? id
        return arrangingRow(symbol(known?.symbol ?? "circle", 14, .medium), name, known?.when ?? "", [moveButton(name) { [weak self] in self?.menu(row) }])
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(layout.shown(section)[row], forType: Self.dragged)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let control = control(info) else { return [] }
        if section == .overflow {
            guard !layout.shown(section).contains(control) else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)
        } else {
            tableView.setDropRow(row < 0 ? numberOfRows(in: tableView) : row, dropOperation: .above)
        }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let control = control(info) else { return false }
        let place = row < 0 ? Int.max >> 1 : layout.shown(section).prefix(row).filter { $0 != control }.count
        // The table has to be done with the drop before its rows change.
        DispatchQueue.main.async { self.move(control, to: self.section, at: place) }
        return true
    }
}
