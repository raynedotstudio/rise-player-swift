import AppKit
import Combine

/// What plays now, what follows, what came before, and the rest of the album.
final class QueuePanel: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Tab: String, CaseIterable {
        case upNext = "UpNext", history = "History", album = "Album"

        var title: String { self == .upNext ? "Up Next" : rawValue }
        var nothing: String {
            switch self {
            case .upNext: "Nothing up next. Add songs, or drop files here."
            case .history: "Songs you have played show here."
            case .album: "No other songs from this album are in the queue."
            }
        }
    }

    private let player = Player.shared
    private let close: () -> Void
    private var order: [Tab] = Tab.allCases
    private static var tab = Tab.upNext
    private let tabs = DropTabs("Queue lists", fills: true)
    private let search = NSSearchField()
    private let table = SongTable()
    private let nowCover = CoverView()
    private let addFiles = ActionButton(title: "Add Files…", image: nil) { PlaybackMenus.addFiles() }
    private let nowTitle = label("", 13, .semibold)
    private let nowArtist = label("", 12, .regular, .secondaryLabelColor)
    private let nothing = label("", 13, .regular, .secondaryLabelColor)
    private let count = label("", 11, .regular, .secondaryLabelColor)
    private let foot = FillView()
    private var stopAfter: IconButton!, pin: IconButton!, more: IconButton!, find: IconButton!, shuffle: IconButton!, repeats: IconButton!
    private var searching: [NSLayoutConstraint] = []
    /// Positions in the queue, as the table shows them.
    private var shown: [Int] = []
    private var songs: [Entry] = []
    private var follow: Set<AnyCancellable> = []
    private static let dragged = NSPasteboard.PasteboardType("studio.rayne.rise.queue")

    /// Under the small player there is less room, and the song that plays is right above.
    private let isCompact: Bool

    init(isCompact: Bool = false, close: @escaping () -> Void) {
        self.isCompact = isCompact
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = QueueDropView { [weak self] urls in self?.add(urls, before: nil) ?? false }
        let heading = label("Queue", 18, .semibold)
        heading.setContentCompressionResistancePriority(.required, for: .horizontal)
        shuffle = IconButton("shuffle", "Shuffle", side: 28, points: 12) { Player.shared.toggleShuffle() }
        repeats = IconButton("repeat", "Repeat", side: 28, points: 12) { Player.shared.cycleRepeat() }
        (shuffle.command, repeats.command) = ("shuffle", "repeat")
        find = IconButton("magnifyingglass", "Search the queue", side: 28, points: 12) { [weak self] in self?.toggleSearch() }
        stopAfter = IconButton("stop.circle", "Stop after this song", side: 28, points: 13) { Player.shared.toggleStopAfter() }
        more = IconButton("ellipsis", "More", side: 28, points: 13) { [weak self] in self?.showMore() }
        pin = IconButton("pin", "Pin to the side", side: 28, points: 12) { Settings.shared.set("Player.SidebarPinned", !Settings.shared.bool("Player.SidebarPinned")) }
        let hide = IconButton("xmark", "Close queue", side: 28, points: 12) { [weak self] in self?.close() }
        tabs.picked = { [weak self] index in
            guard let self else { return }
            Self.tab = order[max(index, 0)]
            reload()
        }
        tabs.canMove = { _ in true }
        tabs.moved = { [weak self] from, to in
            guard let self else { return false }
            order.insert(order.remove(at: from), at: to)
            keepTabs()
            return true
        }
        search.placeholderString = "Search the queue"
        search.delegate = self
        search.isHidden = true

        let card = FillView(Theme.ink(0.07), corners: 12)
        let caption = label("Now playing", 11, .medium, .secondaryLabelColor)
        let names = stack(.vertical, 1, [caption, nowTitle, nowArtist])
        card.add(nowCover, names, stopAfter)
        nowCover.size(48, 48)
        nowCover.pictureSize = .row
        activate(nowCover.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10), nowCover.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                 names.leadingAnchor.constraint(equalTo: nowCover.trailingAnchor, constant: 10), names.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                 names.trailingAnchor.constraint(lessThanOrEqualTo: stopAfter.leadingAnchor, constant: -8), stopAfter.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
                 stopAfter.centerYAnchor.constraint(equalTo: card.centerYAnchor), card.heightAnchor.constraint(equalToConstant: 68))

        card.menu = LaterMenu { MediaBar.menu().taken }

        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.rowHeight = 52
        table.addTableColumn(NSTableColumn(identifier: .init("song")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(jump)
        table.play = { [weak self] in self?.jumpToSelected() }
        table.remove = { [weak self] in self?.remove(self?.table.selectedRowIndexes.map { $0 } ?? []) }
        table.takes = { [weak self] event in self?.nudge(event) ?? false }
        table.makeMenu = { [weak self] in self.flatMap { $0.menu($0.table.clickedRow) } }
        table.registerForDraggedTypes([Self.dragged, .fileURL])
        table.setAccessibilityLabel("Queue")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        nothing.maximumNumberOfLines = 3
        nothing.lineBreakMode = .byWordWrapping
        nothing.alignment = .center

        let buttons = stack(.horizontal, 2, isCompact ? [more] : [shuffle, repeats, find, more, pin, hide])
        view.add(heading, count, buttons, card, tabs, search, scroll, nothing, addFiles, foot)
        makeFoot()
        let under = scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8)
        searching = [under, scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8)]
        addFiles.bezelStyle = .push
        activate(addFiles.topAnchor.constraint(equalTo: nothing.bottomAnchor, constant: 12), addFiles.centerXAnchor.constraint(equalTo: nothing.centerXAnchor))
        // Without its heading and the song that plays it starts with the tabs, and the one button is beside them.
        if isCompact { [heading, count, card].forEach { $0.isHidden = true } }
        activate(heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 4), heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
                 buttons.centerYAnchor.constraint(equalTo: isCompact ? tabs.centerYAnchor : heading.centerYAnchor), buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                 count.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 1), count.leadingAnchor.constraint(equalTo: heading.leadingAnchor), count.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
                 card.topAnchor.constraint(equalTo: count.bottomAnchor, constant: 10), card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                 card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                 isCompact ? tabs.topAnchor.constraint(equalTo: view.topAnchor, constant: 2) : tabs.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 12),
                 tabs.leadingAnchor.constraint(equalTo: card.leadingAnchor), tabs.trailingAnchor.constraint(equalTo: isCompact ? buttons.leadingAnchor : card.trailingAnchor, constant: isCompact ? -6 : 0),
                 search.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8), search.leadingAnchor.constraint(equalTo: card.leadingAnchor), search.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                 under, scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: foot.topAnchor),
                 foot.leadingAnchor.constraint(equalTo: view.leadingAnchor), foot.trailingAnchor.constraint(equalTo: view.trailingAnchor), foot.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 nothing.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), nothing.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 32), nothing.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -48))

        player.$queueVersion.map { _ in () }.merge(with: player.$now.map { _ in () }).receive(on: RunLoop.main).sink { [weak self] in self?.reload() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if ["Player.QueueTabs", "Player.SidebarPinned", "Player.ShuffleRepeatInQueue", "Player.SmartQueue"].contains(note.object as? String) { self?.dress(); self?.reload() }
        }.store(in: &follow)
        dress()
        // There it starts each time with the tab the listener keeps first.
        if isCompact, let first = order.first { Self.tab = first; countTabs() }
    }

    /// Similar songs come from the streaming services, for as long as that part of the app offers them.
    private func makeFoot() {
        guard !isCompact, let smart = Commands.all["smartQueue"] else { return foot.size(nil, 0) }
        let words = stack(.vertical, 1, [label("Smart queue", 13, .medium), label("Adds similar songs when the queue runs out", 11, .regular, .secondaryLabelColor)])
        let on = ClosureSwitch("Smart queue", smart.isOn()) { _ in Commands.run("smartQueue") }
        on.isEnabled = smart.isAvailable()
        foot.colour = Theme.ink(0.05)
        foot.add(words, on)
        activate(words.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: 18), words.topAnchor.constraint(equalTo: foot.topAnchor, constant: 9), words.bottomAnchor.constraint(equalTo: foot.bottomAnchor, constant: -9),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: on.leadingAnchor, constant: -8), on.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -18), on.centerYAnchor.constraint(equalTo: foot.centerYAnchor))
    }

    private func dress() {
        let settings = Settings.shared
        order = settings.string("Player.QueueTabs").split(separator: ",").compactMap { Tab(rawValue: String($0)) }
        if order.isEmpty { order = settings.strings("Player.QueueTabs").compactMap(Tab.init) }
        order += Tab.allCases.filter { !order.contains($0) }
        countTabs()
        tabs.menu = NSMenu([ActionItem("Move Left") { [weak self] in self?.moveTab(-1) }, ActionItem("Move Right") { [weak self] in self?.moveTab(1) }])
        let isPinned = settings.bool("Player.SidebarPinned")
        pin.set(isPinned ? "pin.fill" : "pin", isPinned ? "Unpin from the side" : "Pin to the side")
        pin.isOn = isPinned
        for button in [shuffle!, repeats!] { button.isHidden = !settings.bool("Player.ShuffleRepeatInQueue") }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // The small player has it under itself, and nothing to pin it to.
        pin.isHidden = !(parent is PanelHost)
    }

    private func moveTab(_ by: Int) {
        guard let at = order.firstIndex(of: Self.tab), order.indices.contains(at + by) else { return }
        order.swapAt(at, at + by)
        keepTabs()
    }

    private func keepTabs() { Settings.shared.set("Player.QueueTabs", order.map(\.rawValue).joined(separator: ",")) }

    private func countTabs() {
        let queue = player.queue, counts: [Tab: Int] = [.upNext: queue.upNext.count, .history: queue.played.count, .album: player.restOfAlbum.count]
        tabs.show(order.map { ($0.title, counts[$0] ?? 0) }, selected: order.firstIndex(of: Self.tab) ?? 0)
    }

    private var tab: Tab { Self.tab }
    /// Only what comes next has an order to change, and only all of it.
    private var canArrange: Bool { tab == .upNext && search.stringValue.isEmpty }

    private func toggleSearch() {
        search.isHidden.toggle()
        searching.forEach { $0.isActive = false }
        searching[search.isHidden ? 0 : 1].isActive = true
        find.isOn = !search.isHidden
        if search.isHidden { search.stringValue = ""; reload() } else { view.window?.makeFirstResponder(search) }
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), search.stringValue.isEmpty else { return false }
        toggleSearch()
        return true
    }

    /// For tests, and for what opens the panel to look for something.
    func look(for text: String) {
        if search.isHidden { toggleSearch() }
        search.stringValue = text
        reload()
    }

    private func reload() {
        let queue = player.queue
        if let now = player.now {
            nowTitle.stringValue = now.title
            nowArtist.stringValue = now.artistAlbum
            nowArtist.isHidden = now.artistAlbum.isEmpty
            nowCover.symbol = now.isVideo ? "film" : "music.note"
            nowCover.show(now.path)
        }
        countTabs()
        stopAfter.isOn = queue.stopsAfter
        stopAfter.hint = queue.stopsAfter ? "Keep playing after this song" : "Stop after this song"
        shuffle.isOn = queue.isShuffling
        shuffle.hint = queue.isShuffling ? "Turn off shuffle" : "Shuffle"
        repeats.isOn = queue.repeats != .off
        repeats.set(queue.repeats == .one ? "repeat.1" : "repeat", ["Repeat off", "Repeat all", "Repeat one"][Int(queue.repeats.rawValue)])
        repeats.hint = PlaybackMenus.repeatHint

        let catalog = Library.shared.current(), next = queue.upNext
        // The rows come back one for one, so a file outside the library still has its name.
        let all = catalog?.rows(for: queue.files) ?? []
        guard all.count == queue.files.count else { return }
        let lengths = next.map { all[$0].durationMs }
        // The total is only true when every length is known.
        let total = !lengths.isEmpty && lengths.allSatisfy { $0 > 0 } ? " · " + Format.length(lengths.reduce(0, +)) : ""
        count.stringValue = next.isEmpty ? "Nothing up next" : (next.count == 1 ? "1 song up next" : "\(next.count.formatted()) songs up next") + total

        let kept = Set(table.selectedRowIndexes.filter(shown.indices.contains).map { shown[$0] })
        let words = search.stringValue.lowercased().split(separator: " ")
        shown = (tab == .upNext ? next : tab == .history ? queue.played.reversed() : player.restOfAlbum).filter { position in
            let song = all[position], text = "\(song.title) \(song.artist) \(song.album)".lowercased()
            return words.allSatisfy(text.contains)
        }
        let before = songs.map { $0.paths.first ?? "" }, wasFor = listed
        songs = shown.map { all[$0] }
        listed = "\(tab) " + words.joined(separator: " ")
        addFiles.isHidden = !shown.isEmpty || !words.isEmpty || tab != .upNext
        nothing.stringValue = shown.isEmpty ? (words.isEmpty ? tab.nothing : "No songs in the queue match") : ""
        wasFor == listed ? change(before) : table.reloadData()
        table.selectRowIndexes(IndexSet(shown.indices.filter { kept.contains(shown[$0]) }), byExtendingSelection: false)
    }

    /// Which list is shown, and what is looked for in it.
    private var listed = ""

    /// Rows that come, go or change places do so in sight.
    private func change(_ before: [String]) {
        let now = songs.map { $0.paths.first ?? "" }
        guard Motion.isOn, view.window != nil, !before.isEmpty, max(before.count, now.count) <= 500, before != now, table.numberOfRows == before.count else { return table.reloadData() }
        let changes = now.difference(from: before)
        // Another queue is another list.
        guard changes.count <= 24 else {
            table.reloadData()
            return Motion.crossfade(table, seconds: 0.2)
        }
        var gone = IndexSet(), new = IndexSet()
        for change in changes {
            switch change {
            case .remove(let place, _, _): gone.insert(place)
            case .insert(let place, _, _): new.insert(place)
            }
        }
        table.beginUpdates()
        table.removeRows(at: gone, withAnimation: [.effectFade, .slideUp])
        table.insertRows(at: new, withAnimation: [.effectFade, .slideDown])
        table.endUpdates()
        // Those that stay can have another number by now.
        table.reloadData(forRowIndexes: IndexSet(now.indices), columnIndexes: IndexSet(integer: 0))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { QueueRowBackground() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? QueueRow ?? QueueRow()
        view.identifier = id
        view.play = { [weak self] view in self?.at(view) { self?.player.jump(to: $1) } }
        view.remove = { [weak self] view in self?.at(view) { row, _ in self?.remove([row]) } }
        view.more = { [weak self] view, button in self?.at(view) { row, _ in self?.menu(row)?.drop(from: button) } }
        view.show(songs[row], isSuggested: tab == .upNext && SmartQueue.added.contains(songs[row].paths.first ?? ""))
        return view
    }

    /// Where a row is by now, and the song's place in the queue.
    private func at(_ view: NSView, _ act: (_ row: Int, _ position: Int) -> Void) {
        let row = table.row(for: view)
        if shown.indices.contains(row) { act(row, shown[row]) }
    }

    @objc private func jump() { if shown.indices.contains(table.clickedRow) { player.jump(to: shown[table.clickedRow]) } }
    private func jumpToSelected() { if shown.indices.contains(table.selectedRow) { player.jump(to: shown[table.selectedRow]) } }

    private func remove(_ rows: [Int]) {
        let positions = rows.filter(shown.indices.contains).map { shown[$0] }
        guard !positions.isEmpty else { return }
        player.removeFromQueue(positions)
        Notices.show("Removed from queue", Format.count(positions.count, "song"), symbol: "minus.circle", action: "Undo") { Player.shared.undoQueue() }
    }

    /// Undo and Select All are in the Edit menu, and a tab is moved by dragging it or with its own menu.
    private func showMore() {
        var items = [PlaybackMenus.command("stopAfter"), PlaybackMenus.sorts(), .separator()] + PlaybackMenus.queueEdits()
        if isCompact {
            items = [ActionItem("Search the Queue", Icon.search) { [weak self] in self?.toggleSearch() },
                     PlaybackMenus.command("shuffle"), PlaybackMenus.repeats(), .separator()] + items
        }
        NSMenu.brief(items).drop(from: more)
    }

    private func menu(_ row: Int) -> NSMenu? {
        guard shown.indices.contains(row) else { return nil }
        let rows = table.selectedRowIndexes.contains(row) ? table.selectedRowIndexes.map { $0 } : [row]
        let picked = rows.filter(shown.indices.contains).map { shown[$0] }, song = songs[row]
        let isOne = picked.count == 1
        var items: [NSMenuItem] = isOne ? [ActionItem("Play", Icon.play) { [weak self] in self?.player.jump(to: picked[0]) }] : []
        items += [ActionItem("Play Next", Icon.playNext) { [weak self] in self?.player.playNext(picked) },
                  ActionItem("Play Last", Icon.playLast) { [weak self] in self?.player.playLast(picked) }]
        if isOne, canArrange {
            items.append(submenu("Move", Icon.move, [ActionItem("Move Up", Icon.up) { [weak self] in self?.player.nudge(picked[0], by: -1) }.enabled(row > 0),
                                                     ActionItem("Move Down", Icon.down) { [weak self] in self?.player.nudge(picked[0], by: 1) }.enabled(row < shown.count - 1)]))
        }
        items.append(submenu("Add To", Icon.addTo, Array(Actions.addToMenu(picked.map { player.queue.files[$0] }).dropFirst())))
        let chosen = rows.filter(songs.indices.contains).map { songs[$0] }
        items += Actions.favouriteItems(chosen) + [.separator()]
        if isOne { items += Actions.goingItems(song) + [.separator()] }
        items += [submenu("Share", Icon.share, Actions.shareItems(chosen)), submenu("More", Icon.more, Actions.moreItems(chosen))]
        items += [.separator(), ActionItem("Remove from Queue", Icon.remove) { [weak self] in self?.remove(rows) }]
        if isOne, !song.artist.isEmpty { items.append(ActionItem("Remove Everything by \(song.artist)", "person.crop.circle.badge.minus") { [weak self] in self?.player.removeEverything(by: song.artist) }) }
        return .brief(items)
    }

    // MARK: Dragging

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(shown[row]), forType: Self.dragged)
        return item
    }

    /// Option with the arrows moves the song that is chosen, and it stays chosen.
    private func nudge(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.option), [125, 126].contains(event.keyCode), canArrange, table.selectedRowIndexes.count == 1 else { return false }
        let row = table.selectedRow, by = event.keyCode == 125 ? 1 : -1
        guard shown.indices.contains(row), shown.indices.contains(row + by) else { return true }
        player.nudge(shown[row], by: by)
        DispatchQueue.main.async { [table] in
            table.selectRowIndexes([row + by], byExtendingSelection: false)
            table.scrollRowToVisible(row + by)
        }
        return true
    }

    /// Files from the Finder, before a song or at the end.
    private func add(_ urls: [URL], before: Int?) -> Bool {
        let paths = (try? Core.call("media.droppedToQueue", ["paths": urls.map(\.path)])).flatMap(Core.object) as? [String] ?? []
        guard !paths.isEmpty else { return false }
        player.insert(paths, before: before)
        return true
    }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        let isOwn = info.draggingSource as? NSTableView === tableView
        guard isOwn ? canArrange : !files(info).isEmpty else { return [] }
        // Where the order can't be seen, files go to the end of it.
        if canArrange { tableView.setDropRow(min(max(row, 0), shown.count), dropOperation: .above) } else { tableView.setDropRow(-1, dropOperation: .on) }
        return isOwn ? .move : .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let before = canArrange && shown.indices.contains(row) ? shown[row] : nil
        let moved = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: Self.dragged).flatMap(Int.init) }
        if !moved.isEmpty {
            // Dropped on one of themselves, they go before the next that stays.
            let place = shown.dropFirst(row).first { !moved.contains($0) }
            player.move(moved, before: place)
            return true
        }
        return add(files(info), before: before)
    }
}

/// The panel takes files wherever they are let go on it, and shows that it does.
private final class QueueDropView: NSView {
    private let add: ([URL]) -> Bool
    private let edge = NSView()

    init(_ add: @escaping ([URL]) -> Bool) {
        self.add = add
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingSource == nil ? info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [] : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !files(sender).isEmpty else { return [] }
        edge.wantsLayer = true
        edge.frame = bounds.insetBy(dx: 5, dy: 3)
        edge.layer?.cornerRadius = 12
        edge.layer?.borderWidth = 2
        edge.layer?.borderColor = NSColor.controlAccentColor.cgColor
        addSubview(edge)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { edge.superview == nil ? [] : .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { edge.removeFromSuperview() }
    override func draggingEnded(_ sender: NSDraggingInfo) { edge.removeFromSuperview() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { add(files(sender)) }
}

private final class QueueRowBackground: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 1), xRadius: 8, yRadius: 8).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

private final class QueueRow: NSView {
    private let cover = CoverView()
    private let title = label("", 13, .medium)
    private let artist = label("", 12, .regular, .secondaryLabelColor)
    private let length = label("", 11, .regular, .secondaryLabelColor)
    private let suggested = NSImageView(image: symbol("sparkles", 11) ?? NSImage())
    private let shade = FillView(.black.withAlphaComponent(0.5), corners: 4)
    private var actions = NSStackView()
    /// What its buttons do, which are there while the pointer is on it.
    var play: ((NSView) -> Void)?, remove: ((NSView) -> Void)?, more: ((NSView, NSView) -> Void)?
    private var isPointedAt = false { didSet { if isPointedAt != oldValue { arrange() } } }

    init() {
        super.init(frame: .zero)
        cover.pictureSize = .row
        length.setContentCompressionResistancePriority(.required, for: .horizontal)
        let names = stack(.vertical, 1, [title, artist])
        suggested.contentTintColor = .secondaryLabelColor
        suggested.toolTip = "Added by Smart queue"
        suggested.setAccessibilityLabel("Added by Smart queue")
        add(cover, names, suggested, length)
        let start = IconButton("play.fill", "Play", side: 38, points: 15) { [weak self] in self.map { $0.play?($0) } }
        start.tint = .white
        let drop = IconButton("xmark", "Remove from queue", side: 26, points: 11) { [weak self] in self.map { $0.remove?($0) } }
        weak var button: IconButton?
        let menu = IconButton("ellipsis", "More", side: 26, points: 13) { [weak self] in if let self, let button { more?(self, button) } }
        button = menu
        actions = stack(.horizontal, 2, [drop, menu])
        shade.add(start)
        start.fill(shade)
        add(shade, actions)
        shade.fill(cover)
        activate(actions.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14), actions.centerYAnchor.constraint(equalTo: centerYAnchor))
        arrange()
        cover.size(38, 38)
        activate(cover.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), cover.centerYAnchor.constraint(equalTo: centerYAnchor),
                 names.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 10), names.centerYAnchor.constraint(equalTo: centerYAnchor),
                 names.trailingAnchor.constraint(lessThanOrEqualTo: suggested.leadingAnchor, constant: -4), names.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -4),
                 suggested.trailingAnchor.constraint(equalTo: length.leadingAnchor, constant: -6), suggested.centerYAnchor.constraint(equalTo: centerYAnchor),
                 length.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20), length.centerYAnchor.constraint(equalTo: centerYAnchor))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func arrange() {
        shade.isHidden = !isPointedAt
        actions.isHidden = !isPointedAt
        length.isHidden = isPointedAt
        suggested.isHidden = isPointedAt || !isSuggested
    }

    private var isSuggested = false

    /// Also asked as the list is scrolled, when rows pass under a pointer that stays where it is.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        lookForPointer()
    }

    private func lookForPointer() {
        guard let window, window.isKeyWindow else { isPointedAt = false; return }
        isPointedAt = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) { isPointedAt = true }
    override func mouseExited(with event: NSEvent) { isPointedAt = false }

    func show(_ song: Entry, isSuggested: Bool) {
        self.isSuggested = isSuggested
        arrange()
        cover.symbol = song.isVideo ? "film" : "music.note"
        cover.show(song.paths.first)
        title.stringValue = song.title
        artist.stringValue = song.artist
        artist.isHidden = song.artist.isEmpty
        length.stringValue = song.durationMs > 0 ? Format.time(song.durationMs) : ""
        setAccessibilityLabel([song.title, song.artist].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}
