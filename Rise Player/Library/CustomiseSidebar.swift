import AppKit

/// Every page and group there is, to drag about, show or hide. What is done here shows in the sidebar at once.
final class CustomiseSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let dragged = NSPasteboard.PasteboardType("studio.rayne.rise.sidebar")

    private var layout = SidebarLayout.read()
    /// The group whose pages are listed. Nothing is the sidebar itself.
    private(set) var group = ""
    private let preview = SidebarPreview()
    private let tabs = DropTabs("Sidebar groups")
    private let table = ArrangingTable("Pages", CustomiseSidebar.dragged, height: 42)
    private let nothing = label("Nothing here yet. Drag a page onto this tab.", 13, .regular, .secondaryLabelColor)
    private let card = SettingsBox()
    private let name = NSTextField()
    private var nameRow: NSStackView!
    private var shows: NSButton!, heading: NSButton!, collapsible: NSButton!
    private var up: IconButton!, down: IconButton!
    private var undone: UndoBar!
    private let undos = UndoManager()
    override var undoManager: UndoManager? { undos }
    private var observer: Any?

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }

    override func loadView() {
        view = ArrangingView(undos) { [weak self] in self?.close() }
        view.size(760, 620)
        undone = UndoBar { [weak self] in self?.undos.undo() }

        let previewScroll = NSScrollView()
        previewScroll.documentView = preview
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true
        previewScroll.drawsBackground = false
        let previewBox = SettingsBox(), caption = label("Preview", 12, .semibold, .secondaryLabelColor)
        previewBox.add(caption, previewScroll)
        previewBox.size(232, nil)
        activate(caption.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 10), caption.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 14),
                 previewScroll.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 4), previewScroll.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 2),
                 previewScroll.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -2), previewScroll.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -6))
        preview.pick = { [weak self] id in self?.show(id) }
        preview.open = { [weak self] id in self?.open(id) }
        preview.canPlace = { [weak self] id, group, before in self.map { SidebarLayout.place($0.layout, id, in: group, before: before) != nil } ?? false }
        preview.place = { [weak self] id, group, before in
            guard let self, move(id, to: group, before: before, showing: true) else { return false }
            show(id)
            return true
        }

        tabs.picked = { [weak self] index in if let self { open(ids[index]) } }
        tabs.accepts = { [weak self] index, info in
            guard let self, let id = id(info) else { return false }
            return SidebarLayout.parent(of: id, in: layout) != ids[index] && SidebarLayout.place(layout, id, in: ids[index], before: nil) != nil
        }
        tabs.dropped = { [weak self] index, info in
            guard let self, let id = id(info) else { return false }
            return move(id, to: ids[index], before: nil)
        }
        tabs.canMove = { $0 > 0 }
        tabs.moved = { [weak self] from, to in self?.moveTab(from, to) ?? false }
        let tabScroll = NSScrollView(), tabHolder = FlippedView()
        tabHolder.add(tabs)
        tabScroll.documentView = tabHolder
        tabScroll.drawsBackground = false
        // A scroller would lie over the words. The tab that is open is brought into view, with a part of the next.
        tabScroll.horizontalScrollElasticity = .allowed
        tabScroll.size(nil, 30)
        tabHolder.translatesAutoresizingMaskIntoConstraints = false
        activate(tabs.leadingAnchor.constraint(equalTo: tabHolder.leadingAnchor, constant: 1), tabs.trailingAnchor.constraint(equalTo: tabHolder.trailingAnchor, constant: -1), tabs.centerYAnchor.constraint(equalTo: tabHolder.centerYAnchor),
                 tabHolder.leadingAnchor.constraint(equalTo: tabScroll.contentView.leadingAnchor), tabHolder.topAnchor.constraint(equalTo: tabScroll.contentView.topAnchor), tabHolder.heightAnchor.constraint(equalToConstant: 30))
        let add = IconButton("plus", "Add group", side: 28, points: 13) { [weak self] in self?.addGroup() }
        let tabRow = stack(.horizontal, 6, [tabScroll, add])
        tabRow.distribution = .fill

        makeCard()
        table.dataSource = self
        table.delegate = self
        table.menuFor = { [weak self] row in self?.menu(row) }
        table.open = { [weak self] row in if let self, items[row].group != nil { open(items[row].id) } }
        table.nudge = { [weak self] row, by in self?.nudge(row, by) }
        let scroll = table.framed(), box = SettingsBox()
        box.add(scroll, nothing)
        scroll.fill(box, 2)
        activate(nothing.centerXAnchor.constraint(equalTo: box.centerXAnchor), nothing.centerYAnchor.constraint(equalTo: box.centerYAnchor))
        box.setContentHuggingPriority(.init(1), for: .vertical)
        let right = stack(.vertical, 10, [tabRow, card, box])
        for part in right.arrangedSubviews { part.widthAnchor.constraint(equalTo: right.widthAnchor).isActive = true }
        let middle = stack(.horizontal, 14, [previewBox, right])
        middle.distribution = .fill
        right.setHuggingPriority(.init(1), for: .horizontal)
        middle.alignment = .top
        for part in middle.arrangedSubviews { part.heightAnchor.constraint(equalTo: middle.heightAnchor).isActive = true }
        middle.setHuggingPriority(.init(1), for: .vertical)

        let reset = ActionButton(title: "Reset…", image: nil) { [weak self] in self?.askReset() }
        reset.bezelStyle = .push
        let done = ActionButton(title: "Done", image: nil) { [weak self] in self?.close() }
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        for button in [reset, done] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true }
        let bottom = stack(.horizontal, 12, [reset, undone, done])
        let title = label("Sidebar", 15, .semibold), hint = label("Drag pages or whole groups to move them, and switch off any you don’t need.", 12, .regular, .secondaryLabelColor)
        let all = stack(.vertical, 12, [title, hint, middle, SettingBox("Colourful icons", "Hub.ColourfulIcons"), bottom])
        all.setCustomSpacing(4, after: title)
        view.add(all)
        all.fill(view, 20)
        for part in [middle, bottom] { part.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        observer = NotificationCenter.default.addObserver(forName: .settingChanged, object: nil, queue: .main) { [weak self] note in
            let key = note.object as? String
            MainActor.assumeIsolated { if key == "Hub.ColourfulIcons" || key == SidebarLayout.key { self?.refresh() } }
        }
        reload()
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
    }

    /// What is there to change of the group that is open.
    private func makeCard() {
        name.placeholderString = "Group name"
        name.setAccessibilityLabel("Group name")
        name.delegate = self
        let remove = ActionButton(title: "Remove Group", image: nil) { [weak self] in self?.removeGroup() }
        remove.bezelStyle = .push
        remove.toolTip = "Remove this group. Its pages go back to their usual groups."
        remove.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameRow = stack(.horizontal, 8, [name, remove])
        func box(_ title: String, _ undo: String, _ change: @escaping (inout SidebarEntry, Bool) -> Void) -> NSButton {
            let made = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            made.act { [weak self, weak made] in
                guard let self, let made else { return }
                keep(SidebarLayout.change(group, in: layout) { change(&$0, made.state == .on) }, undo)
            }
            return made
        }
        shows = box("Show this group", "Show Group") { $0.visible = $1 }
        heading = box("Show heading", "Show Heading") { $0.group?.showHeader = $1 }
        collapsible = box("Collapsible group", "Collapsible Group") { $0.group?.collapsible = $1 }
        collapsible.toolTip = "Click its heading in the sidebar to open or close it"
        up = IconButton("arrow.up", "Move group up", side: 26, points: 12) { [weak self] in self?.step(self?.group ?? "", -1) }
        down = IconButton("arrow.down", "Move group down", side: 26, points: 12) { [weak self] in self?.step(self?.group ?? "", 1) }
        let rows = stack(.vertical, 8, [nameRow, stack(.horizontal, 4, [shows, NSView(), up, down]), stack(.horizontal, 18, [heading, collapsible])])
        card.add(rows)
        rows.fill(card, 12)
        for row in rows.arrangedSubviews.prefix(2) { row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true }
    }

    private func close() {
        // A name that is still being typed counts.
        view.window?.makeFirstResponder(nil)
        dismiss(nil)
    }

    // MARK: What it shows

    /// The tabs: the sidebar itself, and then every group.
    private var ids: [String] { [""] + SidebarLayout.groups(layout).map(\.id) }
    private var open: SidebarEntry? { SidebarLayout.find(group, in: layout) }
    private var items: [SidebarEntry] { group.isEmpty ? layout : open?.group?.items ?? [] }
    private var chosen: String? { items.indices.contains(table.selectedRow) ? items[table.selectedRow].id : nil }

    /// It may have been changed in the sidebar itself, or by undoing there.
    private func refresh() {
        layout = SidebarLayout.read()
        reload()
    }

    private func reload() {
        let chosen = self.chosen
        if !group.isEmpty, open == nil { group = "" }
        let tabsShown = [("Main", layout)] + SidebarLayout.groups(layout).map { (SidebarLayout.title($0), $0.group?.items ?? []) }
        tabs.show(tabsShown.map { ($0.0, $0.1.filter(\.visible).count) }, selected: ids.firstIndex(of: group) ?? 0)
        preview.arrangement = layout
        table.reloadData()
        nothing.isHidden = !items.isEmpty
        card.isHidden = group.isEmpty
        if let entry = open, let its = entry.group {
            nameRow.isHidden = its.name == nil
            if name.currentEditor() == nil { name.stringValue = its.name ?? "" }
            shows.state = entry.visible ? .on : .off
            heading.isEnabled = !its.collapsible
            heading.state = its.showHeader || its.collapsible ? .on : .off
            collapsible.state = its.collapsible ? .on : .off
            let among = SidebarLayout.siblings(of: group, in: layout)
            up.isEnabled = among.map { $0.place > 0 } ?? false
            down.isEnabled = among.map { $0.place < $0.all.count - 1 } ?? false
        }
        choose(chosen)
        preview.choose(self.chosen)
    }

    private func choose(_ id: String?) {
        guard let row = items.firstIndex(where: { $0.id == id }) else { return table.deselectAll(nil) }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// Has the pages of a group listed.
    func open(_ id: String) {
        view.window?.makeFirstResponder(table)
        group = id
        reload()
        table.scrollRowToVisible(0)
        if let tab = ids.firstIndex(of: id) {
            view.layoutSubtreeIfNeeded()
            tabs.scrollToVisible(tabs.rect(of: tab).insetBy(dx: -28, dy: 0).intersection(tabs.bounds))
        }
    }

    /// Goes to where a page is listed.
    private func show(_ id: String) {
        let its = SidebarLayout.parent(of: id, in: layout)
        if its != group { open(its) }
        choose(id)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { preview.choose(chosen) }

    // MARK: Changing it

    @discardableResult
    private func keep(_ new: [SidebarEntry]?, _ name: String, _ said: String? = nil) -> Bool {
        guard let new else { NSSound.beep(); return false }
        guard new != layout else { return false }
        let old = layout
        layout = new
        SidebarLayout.keep(new)
        undos.registerUndo(withTarget: self) { target in MainActor.assumeIsolated { target.keep(old, name) } }
        undos.setActionName(name)
        undone.show(undos.isUndoing || undos.isRedoing ? nil : said)
        reload()
        return true
    }

    private func title(_ id: String) -> String { id.isEmpty ? "Main" : SidebarLayout.find(id, in: layout).map(SidebarLayout.title) ?? id }

    @discardableResult
    func move(_ id: String, to group: String, before: String?, showing: Bool = false) -> Bool {
        let name = title(id), isHere = SidebarLayout.parent(of: id, in: layout) == group
        var new = SidebarLayout.place(layout, id, in: group, before: before)
        // Whoever drops it on the sidebar wants to see it there.
        if showing { new = new.map { SidebarLayout.change(id, in: $0) { $0.visible = true } } }
        return keep(new, "Move \(name)", isHere ? "\(name) moved" : "\(name) moved to \(title(group))")
    }

    private func step(_ id: String, _ by: Int) {
        guard let (all, place) = SidebarLayout.siblings(of: id, in: layout), all.indices.contains(place + by) else { return NSSound.beep() }
        let name = title(id)
        keep(SidebarLayout.edit(layout, id, by < 0 ? "up" : "down"), "Move \(name)", "\(name) moved")
    }

    private func nudge(_ row: Int, _ by: Int) {
        let id = items[row].id
        step(id, by)
        choose(id)
    }

    /// A tab dragged over another goes to its side of it, in the group that one is in.
    private func moveTab(_ from: Int, _ to: Int) -> Bool {
        guard to > 0, from != to else { return false }
        let id = ids[from], other = ids[to], parent = SidebarLayout.parent(of: other, in: layout)
        guard let (all, place) = SidebarLayout.siblings(of: other, in: layout) else { return false }
        let before = to < from ? other : all.dropFirst(place + 1).first { $0.id != id }?.id
        guard let new = SidebarLayout.place(layout, id, in: parent, before: before) else { return false }
        let name = title(id)
        return keep(new, "Move \(name)", "\(name) moved")
    }

    func addGroup() {
        guard let new = SidebarLayout.add(layout, group: "New group"), let made = SidebarLayout.groups(new).first(where: { !ids.contains($0.id) }) else { return NSSound.beep() }
        keep(new, "Add Group")
        open(made.id)
        // Its name is the first thing to choose.
        view.window?.makeFirstResponder(name)
    }

    func removeGroup() {
        let id = group, name = title(id)
        view.window?.makeFirstResponder(table)
        guard let new = SidebarLayout.remove(layout, group: id) else { return NSSound.beep() }
        group = ""
        keep(new, "Remove Group", "\(name) removed")
    }

    func controlTextDidChange(_ obj: Notification) { if name.stringValue.count > 40 { name.stringValue = String(name.stringValue.prefix(40)) } }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let old = open?.group?.name, name.stringValue != old else { return }
        guard let new = SidebarLayout.rename(layout, group, to: name.stringValue) else { return name.stringValue = old }
        keep(new, "Rename Group")
    }

    private func askReset() {
        SettingsReset.ask("Reset Sidebar?", "Every option here goes back to its default. You can’t undo this.", over: view.window) { [weak self] in self?.reset() }
    }

    func reset() {
        SettingsReset.reset([SidebarLayout.key, "Hub.ColourfulIcons"])
        undos.removeAllActions()
        undone.show(nil)
        refresh()
    }

    /// The way without dragging.
    func menu(_ row: Int) -> NSMenu? {
        guard items.indices.contains(row) else { return nil }
        let entry = items[row], here = group
        var made: [NSMenuItem] = entry.group == nil ? [] : [ActionItem("Open Group", "folder") { [weak self] in self?.open(entry.id) }, .separator()]
        made += [ActionItem("Move Up", Icon.up) { [weak self] in self?.nudge(row, -1) }.enabled(row > 0), ActionItem("Move Down", Icon.down) { [weak self] in self?.nudge(row, 1) }.enabled(row < items.count - 1)]
        // Only where the core lets it be: no group goes in itself.
        let others = ids.filter { $0 != here && SidebarLayout.place(layout, entry.id, in: $0, before: nil) != nil }
        if !others.isEmpty { made.append(.separator()) }
        made += others.map { other in ActionItem("Move to \(title(other))") { [weak self] in self?.move(entry.id, to: other, before: nil) } }
        return .brief(made)
    }

    // MARK: The list

    private func id(_ info: NSDraggingInfo) -> String? { info.draggingPasteboard.string(forType: Self.dragged) }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = items[row], title = SidebarLayout.title(entry)
        let note = entry.group != nil ? "Group with its own tab"
            : ["devices": "Only shown while a device is plugged in", "cd": "Only shown while a disc is in", "dvd": "Only shown while a disc is in"][entry.id] ?? ""
        let shown = ClosureSwitch("Show \(title)", entry.visible) { [weak self] isOn in
            guard let self else { return }
            keep(SidebarLayout.change(entry.id, in: layout) { $0.visible = isOn }, isOn ? "Show \(title)" : "Hide \(title)")
        }
        let isGroupShown = open?.visible ?? true
        shown.isEnabled = isGroupShown
        let picture = SidebarIcon.image(entry.id, side: 18)
        let cell = arrangingRow(picture, title, note, [shown, moveButton(title) { [weak self] in self?.menu(row) }])
        cell.alphaValue = isGroupShown ? 1 : 0.5
        if !entry.visible { cell.textField?.textColor = .secondaryLabelColor }
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(items[row].id, forType: Self.dragged)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        let row = row < 0 ? items.count : row
        guard let id = id(info), SidebarLayout.place(layout, id, in: group, before: row < items.count ? items[row].id : nil) != nil else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let id = id(info) else { return false }
        // Dropped on itself, it goes before the next that stays.
        let before = items.dropFirst(max(row, 0)).first { $0.id != id }?.id
        // The table has to be done with the drop before its rows change.
        DispatchQueue.main.async {
            self.move(id, to: self.group, before: row < 0 ? nil : before)
            self.choose(id)
        }
        return true
    }
}
