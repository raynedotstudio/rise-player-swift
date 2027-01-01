import AppKit

/// A short list in a frame with + and − under it, as Mac settings have them.
final class EditableList: NSView, SelfRuled, NSTableViewDataSource, NSTableViewDelegate {
    struct Item: Equatable {
        let id: String
        let title: String
        var details = ""
        var symbol: String?
    }

    private static let moved = NSPasteboard.PasteboardType("studio.rayne.rise.player.row")
    private let table = DeleteTable()
    private let empty: NSTextField
    private let adds: IconButton?
    private let removes: IconButton
    private let removed: ([String]) -> Void
    private let ordered: (([String]) -> Void)?

    var items: [Item] = [] {
        didSet {
            guard items != oldValue else { return }
            table.reloadData()
            empty.isHidden = !items.isEmpty
            selected()
        }
    }

    /// Without `add` there is no +, and without `ordered` nothing can be dragged.
    init(_ name: String, empty: String, height: CGFloat = 110, removeName: String = "Remove the chosen one", extra: [NSView] = [],
         add: ((NSView) -> Void)? = nil, removed: @escaping ([String]) -> Void, ordered: (([String]) -> Void)? = nil) {
        self.empty = label(empty, 12, .regular, .secondaryLabelColor)
        self.removed = removed
        self.ordered = ordered
        weak var place: IconButton?
        adds = add.map { add in IconButton("plus", "Add to the list", side: 24, points: 11) { place.map(add) } }
        place = adds
        var act: () -> Void = {}
        removes = IconButton("minus", removeName, side: 24, points: 11) { act() }
        super.init(frame: .zero)
        act = { [weak self] in self?.remove() }

        table.headerView = nil
        table.style = .fullWidth
        table.rowHeight = 26
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.dataSource = self
        table.delegate = self
        table.deleted = { [weak self] in self?.remove() }
        table.setAccessibilityLabel(name)
        if ordered != nil { table.registerForDraggedTypes([Self.moved]) }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .lineBorder
        scroll.backgroundColor = .textBackgroundColor
        for button in [adds, removes].compactMap({ $0 }) { button.refusesFirstResponder = false }
        let buttons = stack(.horizontal, 2, [adds, removes].compactMap { $0 })
        let row = stack(.horizontal, 8, [buttons, NSView()] + extra)
        self.add(scroll, row, self.empty)
        activate(scroll.topAnchor.constraint(equalTo: topAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
                 scroll.heightAnchor.constraint(equalToConstant: height), row.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
                 row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
                 self.empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), self.empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor))
        selected()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func selected() { removes.isEnabled = !table.selectedRowIndexes.isEmpty }

    private func remove() {
        let ids = table.selectedRowIndexes.filter(items.indices.contains).map { items[$0].id }
        if !ids.isEmpty { removed(ids) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableViewSelectionDidChange(_ notification: Notification) { selected() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = NSTableCellView()
        let title = label(item.title)
        title.lineBreakMode = .byTruncatingMiddle
        title.toolTip = item.title
        cell.textField = title
        let details = label(item.details, 11, .regular, .secondaryLabelColor)
        details.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        var views: [NSView] = [title, details]
        if let name = item.symbol {
            let picture = NSImageView(image: symbol(name, 12))
            picture.contentTintColor = .secondaryLabelColor
            views.insert(picture, at: 0)
        }
        let line = stack(.horizontal, 7, views)
        cell.add(line)
        activate(line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6), line.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
                 line.centerYAnchor.constraint(equalTo: cell.centerYAnchor))
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard ordered != nil else { return nil }
        let item = NSPasteboardItem()
        item.setString(items[row].id, forType: Self.moved)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let ids = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: Self.moved) }
        guard !ids.isEmpty else { return false }
        let all = items.map(\.id)
        let before = all.prefix(row).filter { !ids.contains($0) }
        ordered?(before + ids + all.dropFirst(row).filter { !ids.contains($0) })
        return true
    }
}

/// A table whose Delete key deletes.
private final class DeleteTable: NSTableView {
    var deleted: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { deleted() } else { super.keyDown(with: event) }
    }
}
