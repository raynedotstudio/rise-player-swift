import AppKit

/// The sidebar as it will be, in little. Whole groups and single pages are dragged about in it, and one that was hidden shows once it is dropped here.
final class SidebarPreview: NSOutlineView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Node: NSObject {
        let entry: SidebarEntry
        let children: [Node]

        init(_ entry: SidebarEntry) {
            self.entry = entry
            children = Self.shown(entry.group?.items ?? [])
        }

        static func shown(_ entries: [SidebarEntry]) -> [Node] { entries.filter(\.visible).map(Node.init) }
    }

    var arrangement: [SidebarEntry] = [] { didSet { fill() } }
    var pick: (String) -> Void = { _ in }
    var open: (String) -> Void = { _ in }
    /// What is dropped, the group it is dropped in, and what it is to stand before.
    var place: (String, String, String?) -> Bool = { _, _, _ in false }
    /// Whether that can be, for the line to show only where it can.
    var canPlace: (String, String, String?) -> Bool = { _, _, _ in false }
    private var nodes: [Node] = []
    private var isFilling = false

    init() {
        super.init(frame: .zero)
        style = .inset
        headerView = nil
        backgroundColor = .clear
        rowSizeStyle = .custom
        rowHeight = 26
        indentationPerLevel = 14
        let column = NSTableColumn(identifier: .init("main"))
        addTableColumn(column)
        outlineTableColumn = column
        dataSource = self
        delegate = self
        registerForDraggedTypes([CustomiseSidebar.dragged])
        setAccessibilityLabel("Preview")
        target = self
        doubleAction = #selector(opened)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func fill() {
        let chosen = (item(atRow: selectedRow) as? Node)?.entry.id
        isFilling = true
        nodes = Node.shown(arrangement)
        reloadData()
        expandItem(nil, expandChildren: true)
        isFilling = false
        choose(chosen)
    }

    func choose(_ id: String?) {
        isFilling = true
        defer { isFilling = false }
        guard let row = (0..<numberOfRows).first(where: { (item(atRow: $0) as? Node)?.entry.id == id }) else { return deselectAll(nil) }
        selectRowIndexes([row], byExtendingSelection: false)
        scrollRowToVisible(row)
    }

    @objc private func opened() { if let node = item(atRow: clickedRow) as? Node, node.entry.group != nil { open(node.entry.id) } }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? nodes.count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Node)?.children[index] ?? nodes[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as! Node).entry.group != nil }
    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { false }
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { false }
    func outlineViewSelectionDidChange(_ notification: Notification) { if !isFilling, let node = item(atRow: selectedRow) as? Node { pick(node.entry.id) } }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let entry = (item as! Node).entry, title = SidebarLayout.title(entry), cell = NSTableCellView(), words = label(title, 12)
        var parts: [NSView] = [words]
        if let group = entry.group {
            // A heading that the sidebar leaves out is still what the group is dragged by.
            let shows = group.showHeader || group.collapsible
            words.font = Typeface.font(11, .semibold)
            words.textColor = shows ? .secondaryLabelColor : .tertiaryLabelColor
            let grip = NSImageView(image: symbol("line.3.horizontal", 10, .medium))
            grip.contentTintColor = .tertiaryLabelColor
            parts.insert(grip, at: 0)
            if group.collapsible {
                let arrow = NSImageView(image: symbol("chevron.down", 9, .semibold))
                arrow.contentTintColor = .secondaryLabelColor
                parts.append(arrow)
            }
            cell.toolTip = shows ? nil : "Its heading is not shown in the sidebar"
        } else {
            let picture = NSImageView()
            picture.image = SidebarIcon.image(entry.id, side: 15)
            picture.size(18, nil)
            parts.insert(picture, at: 0)
        }
        let row = stack(.horizontal, 6, parts)
        cell.add(row)
        cell.textField = words
        activate(row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), row.centerYAnchor.constraint(equalTo: cell.centerYAnchor), row.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2))
        return cell
    }

    // MARK: Dragging

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        let made = NSPasteboardItem()
        made.setString((item as! Node).entry.id, forType: CustomiseSidebar.dragged)
        return made
    }

    private func target(_ info: NSDraggingInfo, _ item: Any?, _ index: Int) -> (id: String, group: String, before: String?)? {
        let node = item as? Node
        // Pages hold nothing, so on one is no place.
        guard let id = info.draggingPasteboard.string(forType: CustomiseSidebar.dragged), node == nil || node?.entry.group != nil else { return nil }
        let among = node?.children ?? nodes
        return (id, node?.entry.id ?? "", index >= 0 && index < among.count ? among[index].entry.id : nil)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let to = target(info, item, index), canPlace(to.id, to.group, to.before) else { return [] }
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let to = target(info, item, index), canPlace(to.id, to.group, to.before) else { return false }
        // The list has to be done with the drop before its rows change.
        DispatchQueue.main.async { _ = self.place(to.id, to.group, to.before) }
        return true
    }
}
