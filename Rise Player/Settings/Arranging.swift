import AppKit

/// The parts that the sheets for arranging things share: the playback buttons, and the pages of the sidebar.

/// Tabs that say how much is in each, take what is dropped on them, and can be dragged into another order.
final class DropTabs: NSSegmentedControl {
    var picked: (Int) -> Void = { _ in }
    var accepts: (Int, NSDraggingInfo) -> Bool = { _, _ in false }
    var dropped: (Int, NSDraggingInfo) -> Bool = { _, _ in false }
    /// Whether a tab can be dragged, and what to do once it is over another. That says whether it went there.
    var canMove: (Int) -> Bool = { _ in false }
    var moved: (Int, Int) -> Bool = { _, _ in false }
    private let mark = NSView()

    init(_ name: String, fills: Bool = false) {
        super.init(frame: .zero)
        trackingMode = .selectOne
        segmentDistribution = fills ? .fillEqually : .fit
        target = self
        action = #selector(changed)
        setAccessibilityLabel(name)
        mark.wantsLayer = true
        mark.isHidden = true
        addSubview(mark)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { picked(selectedSegment) }

    func show(_ tabs: [(title: String, count: Int)], selected: Int) {
        if segmentCount != tabs.count { segmentCount = tabs.count }
        for (index, tab) in tabs.enumerated() {
            let words = tab.count > 0 ? "\(tab.title)  \(tab.count.formatted())" : tab.title
            setLabel(words, forSegment: index)
            if segmentDistribution == .fit { setWidth(min(ceil((words as NSString).size(withAttributes: [.font: font ?? .systemFont(ofSize: 13)]).width) + 22, 180), forSegment: index) }
            setToolTip(tab.title, forSegment: index)
        }
        selectedSegment = selected
    }

    // MARK: Where they are

    func rect(of segment: Int) -> NSRect {
        guard segmentDistribution == .fit else {
            let each = bounds.width / CGFloat(max(segmentCount, 1))
            return NSRect(x: each * CGFloat(segment), y: 0, width: each, height: bounds.height)
        }
        let widths = (0..<segmentCount).map { width(forSegment: $0) }
        let scale = bounds.width / max(widths.reduce(0, +), 1)
        return NSRect(x: widths.prefix(segment).reduce(0, +) * scale, y: 0, width: widths[segment] * scale, height: bounds.height)
    }

    func segment(at x: CGFloat) -> Int? { (0..<segmentCount).first { rect(of: $0).minX <= x && x < rect(of: $0).maxX } }

    // MARK: Dragging the tabs

    override func mouseDown(with event: NSEvent) {
        let start = convert(event.locationInWindow, from: nil).x
        guard isEnabled, var held = segment(at: start) else { return super.mouseDown(with: event) }
        if held != selectedSegment { selectedSegment = held; picked(held) }
        var isDragging = false
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type != .leftMouseUp {
            let x = convert(next.locationInWindow, from: nil).x
            isDragging = isDragging || abs(x - start) > 6
            guard isDragging, canMove(held), let over = segment(at: x), over != held else { continue }
            // A wide tab would jump back and forth over a narrow one, unless the pointer is where it will be.
            let its = rect(of: over), width = rect(of: held).width
            guard over > held ? x > its.maxX - min(width, its.width) : x < its.minX + min(width, its.width) else { continue }
            if moved(held, over) { held = over }
        }
    }

    // MARK: Dropping on them

    private func over(_ info: NSDraggingInfo) -> Int? {
        segment(at: convert(info.draggingLocation, from: nil).x).flatMap { accepts($0, info) ? $0 : nil }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let tab = over(sender)
        mark.isHidden = tab == nil
        guard let tab else { return [] }
        mark.frame = rect(of: tab).insetBy(dx: 1, dy: 1)
        mark.layer?.cornerRadius = 6
        mark.layer?.borderWidth = 2
        mark.layer?.borderColor = NSColor.controlAccentColor.cgColor
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { mark.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { mark.isHidden = true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { over(sender).map { dropped($0, sender) } ?? false }
}

/// Says for a while what was just done, with a button that takes it back.
final class UndoBar: NSView {
    private let words = label("", 12, .regular, .secondaryLabelColor)
    /// Hidden rather than all of it, so that what is beside it stays where it is.
    private var row: NSView!
    private var timer: Timer?

    init(_ undo: @escaping () -> Void) {
        super.init(frame: .zero)
        let button = ActionButton(title: "Undo", image: nil, handler: undo)
        button.bezelStyle = .push
        button.controlSize = .small
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        row = stack(.horizontal, 8, [words, button])
        row.isHidden = true
        add(row)
        activate(row.centerXAnchor.constraint(equalTo: centerXAnchor), row.centerYAnchor.constraint(equalTo: centerYAnchor), row.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor), heightAnchor.constraint(equalToConstant: 24))
        setContentHuggingPriority(.init(1), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }
    var text: String? { row.isHidden ? nil : words.stringValue }

    func show(_ text: String?) {
        timer?.invalidate()
        row.isHidden = text == nil
        guard let text else { return }
        words.stringValue = text
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        timer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.row.isHidden = true } }
    }
}

/// The page of such a sheet: Escape closes it, and Command-Z takes back what was done on it.
final class ArrangingView: NSView {
    private let undos: UndoManager
    private let close: () -> Void

    init(_ undos: UndoManager, close: @escaping () -> Void) {
        self.undos = undos
        self.close = close
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Letters that are being typed have an undo of their own.
        guard event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z", !(window?.firstResponder is NSTextView) else { return super.performKeyEquivalent(with: event) }
        event.modifierFlags.contains(.shift) ? undos.redo() : undos.undo()
        return true
    }
}

/// A list of what is on a tab. Its rows are dragged, and everything a drag does is in their menu and on the keys too.
final class ArrangingTable: NSTableView {
    var menuFor: (Int) -> NSMenu? = { _ in nil }
    /// Option with an arrow moves the row that is chosen: -1 is up and 1 is down.
    var nudge: (Int, Int) -> Void = { _, _ in }
    var open: (Int) -> Void = { _ in }

    init(_ name: String, _ kind: NSPasteboard.PasteboardType, height: CGFloat) {
        super.init(frame: .zero)
        style = .inset
        headerView = nil
        rowHeight = height
        backgroundColor = .clear
        addTableColumn(NSTableColumn(identifier: .init("main")))
        registerForDraggedTypes([kind])
        draggingDestinationFeedbackStyle = .gap
        setAccessibilityLabel(name)
        target = self
        doubleAction = #selector(opened)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// In a scroll view with the thin edge of a card.
    func framed() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = self
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        return scroll
    }

    @objc private func opened() { if clickedRow >= 0 { open(clickedRow) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { selectRowIndexes([row], byExtendingSelection: false) }
        return menuFor(row)
    }

    override func keyDown(with event: NSEvent) {
        let row = selectedRow
        guard row >= 0 else { return super.keyDown(with: event) }
        switch (event.keyCode, event.modifierFlags.contains(.option)) {
        case (126, true): nudge(row, -1)
        case (125, true): nudge(row, 1)
        case (36, _), (76, _): open(row)
        // Space opens what can be done with it, for whoever does not use a pointer.
        case (49, _): menuFor(row)?.popUp(positioning: nil, at: NSPoint(x: 20, y: rect(ofRow: row).maxY), in: self)
        default: super.keyDown(with: event)
        }
    }
}

/// A row of such a list: a picture on a tile, a name with a note under it, and what can be changed at the end.
@MainActor
func arrangingRow(_ picture: NSImage?, _ title: String, _ note: String, _ ends: [NSView]) -> NSTableCellView {
    let cell = NSTableCellView(), tile = FillView(.quaternarySystemFill, corners: 7), image = NSImageView()
    image.image = picture
    image.contentTintColor = .labelColor
    tile.add(image)
    tile.size(30, 30)
    let name = label(title)
    name.toolTip = title
    let words = stack(.vertical, 1, note.isEmpty ? [name] : [name, label(note, 11, .regular, .secondaryLabelColor)])
    let row = stack(.horizontal, 10, [tile, words, NSView()] + ends)
    row.setHuggingPriority(.init(1), for: .horizontal)
    cell.add(row)
    cell.textField = name
    activate(image.centerXAnchor.constraint(equalTo: tile.centerXAnchor), image.centerYAnchor.constraint(equalTo: tile.centerYAnchor), row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
             row.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), row.centerYAnchor.constraint(equalTo: cell.centerYAnchor))
    return cell
}

/// The button at the end of a row, with the ways to move it that need no dragging.
@MainActor
func moveButton(_ title: String, _ menu: @escaping () -> NSMenu?) -> IconButton {
    let button = IconButton("ellipsis", "Move \(title)", side: 26, points: 13) {}
    button.act { [weak button] in if let button { menu()?.drop(from: button) } }
    return button
}

/// A tick box that is a setting, with what it means under it.
final class SettingBox: NSButton {
    private let key: String
    private var observer: Any?

    init(_ title: String, _ key: String) {
        self.key = key
        super.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        target = self
        action = #selector(ticked)
        observer = NotificationCenter.default.addObserver(forName: .settingChanged, object: nil, queue: .main) { [weak self] note in
            let changed = note.object as? String
            MainActor.assumeIsolated { if changed == key { self?.refresh() } }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    @objc private func ticked() { Settings.shared.set(key, state == .on) }
    private func refresh() { state = Settings.shared.bool(key) ? .on : .off }

    static func explained(_ title: String, _ key: String, _ note: String) -> NSView {
        let box = SettingBox(title, key), words = stack(.horizontal, 0, [label(note, 11, .regular, .secondaryLabelColor)])
        box.setAccessibilityHelp(note)
        words.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        return stack(.vertical, 1, [box, words])
    }
}
