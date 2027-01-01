import AppKit
import Combine

/// Songs under a page's header, with what else the page has to show after them. There can be very many, so
/// rows are used again and nothing is asked of the core or the settings for one of them.
class SongListPage: ScrollingPage, Finds, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row { case header, heading(Int), song(Int), footer }

    let table = SongTable()
    private(set) var songs: [Entry] = []
    private var rows: [Row] = []
    private var headings: [(first: Int, title: String)] = []
    /// The groups as they came, each with where its songs end.
    private var groups: [(title: String, songs: Range<Int>)] = []
    /// What is looked for, and what the songs are called, which is only read while something is.
    private(set) var wanted = Wanted()
    private var names: [String] = []
    private var nothing: NSView?
    /// Where the page was before anything was looked for.
    private var before: CGFloat?
    var findsIn: String? { nil }
    /// Every song by itself, in the order of the list.
    var paths: [String] { songs.compactMap(\.paths.first) }
    private var header = NSView()
    private var headerHeight: CGFloat = 0
    private var footer: NSView?
    private var footerHeight: CGFloat = 0
    /// Track numbers in place of covers, as on an album.
    var isAlbum = false
    /// The songs may be dragged into another order.
    var canArrange: Bool { false }
    private var look = RowLook([])
    private var made: Jumps?
    override var jumps: Jumps? { wanted.isEmpty ? made : nil }
    private var follow: Set<AnyCancellable> = []
    private static let dragged = NSPasteboard.PasteboardType("studio.rayne.rise.row")

    override func loadView() {
        super.loadView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.usesAutomaticRowHeights = false
        table.addTableColumn(NSTableColumn(identifier: .init("song")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.play = { [weak self] in self?.playSelected() }
        table.remove = { [weak self] in self?.removeSelected() }
        table.write = { [weak self] in
            guard let self else { return }
            Actions.copy(selected.map { self.songs[$0] })
        }
        table.canRemove = { [weak self] in self?.canRemove == true }
        table.makeMenu = { [weak self] in self?.menu() }
        table.registerForDraggedTypes([Self.dragged])
        table.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setAccessibilityLabel("Songs")
        scroll.documentView = table
        let player = Player.shared
        player.$now.map { $0?.path }.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.markPlaying() }.store(in: &follow)
        player.$isPlaying.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.markPlaying() }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.markPlaying() }.store(in: &follow)
    }

    /// A header that scrolls with the songs, for pages that have no `PageHeader`.
    func setHeader(_ view: NSView, height: CGFloat) {
        header = view
        headerHeight = height
    }

    func setFooter(_ view: NSView?, height: CGFloat) {
        footer = view
        footerHeight = height
    }

    /// With groups, the list and what it plays have their order.
    func show(_ songs: [Entry], groups: [RowGroup] = [], letters: [JumpLetter] = [], jumps wantsJumps: Bool = true, empty: @autoclosure () -> NSView?) {
        let kept = Set(selected.compactMap { self.songs[$0].paths.first })
        self.groups = []
        if groups.isEmpty {
            self.songs = songs
        } else {
            var ordered: [Entry] = []
            ordered.reserveCapacity(songs.count)
            for group in groups {
                let first = ordered.count
                ordered += group.rows.map { songs[$0] }
                self.groups.append((group.title, first..<ordered.count))
            }
            self.songs = ordered
        }
        names = []
        made = groups.isEmpty || !wantsJumps ? nil : Jumps(groups, letters) { [weak self] in self?.go(toGroup: $0) }
        look = RowLook(self.songs)
        nothing = songs.isEmpty ? empty() : nil
        lay(kept)
    }

    /// Makes the rows, of the songs that are looked for only. They keep their places in the whole list, so that is what plays.
    private func lay(_ kept: Set<String>) {
        if wanted.isEmpty { names = [] } else if names.isEmpty { names = songs.map(\.plain) }
        var rows: [Row] = [.header]
        rows.reserveCapacity(songs.count + groups.count + 2)
        headings = []
        func list(_ range: Range<Int>) -> [Row] { (wanted.isEmpty ? Array(range) : range.filter { wanted.fits(plain: names[$0]) }).map(Row.song) }
        if groups.isEmpty { rows += list(songs.indices) }
        for group in groups {
            let own = list(group.songs)
            guard !own.isEmpty || wanted.isEmpty else { continue }
            rows.append(.heading(headings.count))
            headings.append((rows.count - 1, group.title))
            rows += own
        }
        let others = sift(hasSongs: rows.count > 1)
        let isNone = !wanted.isEmpty && rows.count == 1 && !others
        if footer != nil { rows.append(.footer) }
        self.rows = rows
        table.reloadData()
        if !kept.isEmpty {
            table.selectRowIndexes(IndexSet(rows.indices.filter { row in index(row).map { songs[$0].paths.first.map(kept.contains) == true } == true }), byExtendingSelection: false)
        }
        settle(empty: nothing ?? (isNone ? noneFound() : nil), below: headerHeight)
        didScroll()
    }

    /// Leaves what is looked for of the rest of the page, and says whether there is any.
    func sift(hasSongs: Bool) -> Bool { false }

    func find(_ text: String) {
        let new = Wanted(text)
        guard new != wanted else { return }
        let was = offset
        if wanted.isEmpty { before = super.offset }
        wanted = new
        lay(Set(selected.compactMap { songs[$0].paths.first }))
        // What is found begins under the header, however far down the list was.
        goTo(new.isEmpty ? was : min(super.offset, max(headerHeight - 120, 0)))
        if new.isEmpty { before = nil }
    }

    /// Coming back, nothing is looked for, so what counts is the place in the whole list.
    override var offset: CGFloat {
        get { before ?? super.offset }
        set { super.offset = newValue }
    }

    /// The rows that can be seen, with their songs.
    var shownRows: [(row: SongRow, song: Entry)] {
        let seen = table.rows(in: table.visibleRect)
        return (seen.lowerBound..<seen.upperBound).compactMap { at in
            guard let song = index(at), let row = table.view(atColumn: 0, row: at, makeIfNecessary: true) as? SongRow else { return nil }
            return (row, songs[song])
        }
    }

    /// The place in the whole list of the song in this row.
    func index(_ row: Int) -> Int? { if rows.indices.contains(row), case .song(let index) = rows[row] { index } else { nil } }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .header: max(headerHeight, 1)
        case .heading: 40
        case .song: look.height
        case .footer: max(footerHeight, 1)
        }
    }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet { proposed.filteredIndexSet { index($0) != nil } }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SongRowBackground() }
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { index(row).map { songs[$0].title } }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .song(let index):
            let id = NSUserInterfaceItemIdentifier("row")
            let view = tableView.makeView(withIdentifier: id, owner: nil) as? SongRow ?? SongRow()
            view.identifier = id
            view.show(songs[index], number: isAlbum ? songs[index].trackNumber : nil, shaded: row % 2 == 1, look)
            view.playing = state(songs[index])
            view.play = { [weak self] in self?.play(from: index) }
            view.openArtist = { [weak self] in self?.openArtist(of: $0) }
            view.openAlbum = { [weak self] in self?.openAlbum(of: $0) }
            return view
        case .heading(let group):
            let holder = NSView()
            let title = headings[group].title
            let words: NSView = jumps.map { jumps in GroupHeading(title, points: 16) { jumps.open(from: $0, $0.bounds) } } ?? label(title, 16, .semibold)
            holder.add(words)
            activate(words.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: pageHeader == nil ? 28 : 24), words.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -6),
                     words.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -28))
            return holder
        case .header, .footer:
            let holder = NSView()
            let isHeader = row == 0
            if let inside = isHeader ? header : footer {
                holder.add(inside)
                inside.fill(holder)
            }
            return holder
        }
    }

    private func state(_ song: Entry) -> SongRow.Playing {
        guard let now = Player.shared.now, song.paths.contains(now.path) else { return .no }
        return Player.shared.isPlaying ? .playing : .paused
    }

    private func markPlaying() {
        table.enumerateAvailableRowViews { _, row in
            guard let index = self.index(row), let view = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SongRow else { return }
            view.playing = self.state(self.songs[index])
        }
    }

    override func looksChanged() {
        super.looksChanged()
        let hold = held
        look = RowLook(songs)
        // Rows that only change their height move there by themselves, and are drawn halfway.
        let was = offset, chosen = table.selectedRowIndexes
        table.reloadData()
        table.selectRowIndexes(chosen, byExtendingSelection: false)
        guard let hold else { return goTo(was) }
        Motion.crossfade(scroll)
        goTo(min(max(table.rect(ofRow: hold.row).midY - hold.middle + scroll.contentInsets.top, 0), lowest))
    }

    /// The row under the fingers, and where its middle is in what is seen, when its height is about to change.
    private var held: (row: Int, middle: CGFloat)? {
        guard look.height != Theme.rowHeight, super.offset > 40 else { return nil }
        let top = scroll.contentView.bounds.minY
        var row = pinchPoint.map { table.row(at: NSPoint(x: 10, y: table.convert($0, from: nil).y)) } ?? -1
        if index(row) == nil { row = table.row(at: NSPoint(x: 10, y: top + scroll.contentView.bounds.height / 2)) }
        return index(row) == nil ? nil : (row, table.rect(ofRow: row).midY - top)
    }

    private static let heights = ["Compact", "Normal", "Roomy"]

    private func height(after steps: Int) -> String? {
        let place = (Self.heights.firstIndex(of: Settings.shared.string("Look.RowHeight")) ?? 1) + steps
        return !songs.isEmpty && Self.heights.indices.contains(place) ? Self.heights[place] : nil
    }

    override func canZoom(_ steps: Int) -> Bool { height(after: steps) != nil }

    override func zoom(_ steps: Int) -> Bool {
        guard let new = height(after: steps) else { return false }
        Settings.shared.set("Look.RowHeight", new)
        return true
    }

    private var prepared = 0..<0

    /// The covers of the next rows, whichever way the list goes, are read before they are in sight.
    private func prepareCovers() {
        guard look.covers, !isAlbum, rows.count > 1 else { return }
        let seen = table.rows(in: scroll.contentView.bounds)
        guard seen.length > 0, abs(seen.location - prepared.lowerBound) >= 6 else { return }
        let isDown = seen.location > prepared.lowerBound
        prepared = seen.lowerBound..<seen.upperBound
        let next = isDown ? seen.upperBound..<min(seen.upperBound + 24, rows.count) : max(seen.lowerBound - 24, 0)..<seen.lowerBound
        Artwork.shared.prepare(next.compactMap { index($0).flatMap { songs[$0].art }.map { ($0, .row) } })
    }

    // MARK: Groups

    private func go(toGroup group: Int) {
        guard headings.indices.contains(group) else { return }
        let to = { [self] in goTo(table.rect(ofRow: headings[group].first).minY + scroll.contentInsets.top - (pageHeader.map { $0.shownHeight - ($0.heading == nil ? 0 : 26) } ?? 56)) }
        to()
        // The header is only small once the list is scrolled.
        DispatchQueue.main.async(execute: to)
    }

    override func didScroll() {
        super.didScroll()
        prepareCovers()
        guard let pageHeader else { return }
        guard let jumps, pageHeader.isScrolled, !headings.isEmpty else { return pageHeader.heading = nil }
        let row = table.row(at: NSPoint(x: 10, y: scroll.contentView.bounds.minY + pageHeader.shownHeight))
        guard row >= 0 else { return }
        var low = 0, high = headings.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if headings[middle].first <= row { low = middle } else { high = middle - 1 }
        }
        pageHeader.heading = headings[low].title
        pageHeader.openHeading = { jumps.open(from: $0, $0.bounds) }
    }

    // MARK: Doing

    var selected: [Int] { table.selectedRowIndexes.compactMap(index) }

    func select(songs range: Range<Int>) {
        table.selectRowIndexes(IndexSet(rows.indices.filter { index($0).map(range.contains) == true }), byExtendingSelection: false)
    }

    @objc private func clicked() {
        guard !Settings.shared.bool("Hub.DoubleClickPlays"), let event = NSApp.currentEvent, event.clickCount == 1,
              event.modifierFlags.intersection([.command, .shift, .control]).isEmpty, let index = index(table.clickedRow) else { return }
        play(from: index)
    }

    @objc private func doubleClicked() { if Settings.shared.bool("Hub.DoubleClickPlays"), let index = index(table.clickedRow) { play(from: index) } }

    /// One song starts the list there. Several are what is wanted, and nothing else.
    private func playSelected() {
        let chosen = selected
        if chosen.count > 1 { play(only: chosen) } else if let first = chosen.first { play(from: first) }
    }

    /// Plays the whole list, starting here.
    func play(from index: Int) { Player.shared.play(paths, at: index) }
    func play(only chosen: [Int]) { Player.shared.play(chosen.compactMap { songs[$0].paths.first }) }

    /// Where the names in a row lead.
    func openArtist(of song: Entry) { if let first = Library.shared.recent()?.artists(of: song).first { Actions.openArtist(first) } }
    func openAlbum(of song: Entry) { Actions.openAlbum(of: song) }

    func removeSelected() {}
    var canRemove: Bool { false }
    /// What a page of its own order can do with its rows.
    func rowActions(_ indexes: [Int]) -> (arrange: [NSMenuItem], remove: NSMenuItem?) { ([], nil) }

    private func menu() -> NSMenu? {
        guard let clicked = index(table.clickedRow) else { return nil }
        return menu(of: selected.contains(clicked) ? selected : [clicked])
    }

    func menu(of chosen: [Int]) -> NSMenu? {
        let own = rowActions(chosen)
        return Actions.menu(chosen.map { songs[$0] }, play: { [weak self] in
            chosen.count == 1 ? self?.play(from: chosen[0]) : self?.play(only: chosen)
        }, arrange: own.arrange, remove: own.remove)
    }

    // MARK: Dragging

    /// Puts songs, by the places they have, before the one that is at `place` now.
    func arrange(_ chosen: [Int], before place: Int) {}

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let index = index(row), let path = songs[index].paths.first else { return nil }
        let item = NSPasteboardItem()
        if !path.contains("://") { item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL) }
        item.setString(String(index), forType: Self.dragged)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard canArrange, wanted.isEmpty, info.draggingSource as? NSTableView === tableView, operation == .above, row >= 1, row <= songs.count + 1 else { return [] }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let chosen = (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: Self.dragged).flatMap(Int.init) }
        guard !chosen.isEmpty else { return false }
        arrange(chosen.sorted(), before: row - 1)
        return true
    }
}

final class SongTable: NSTableView, NSMenuItemValidation {
    var play: () -> Void = {}
    var remove: () -> Void = {}
    var canRemove: () -> Bool = { false }
    /// Puts what is chosen on the clipboard.
    var write: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }
    /// Whether a key was for whoever has the list.
    var takes: (NSEvent) -> Bool = { _ in false }

    override func keyDown(with event: NSEvent) {
        if takes(event) { return }
        switch event.keyCode {
        case 36, 76: play()
        case 51, 117: remove()
        default: super.keyDown(with: event)
        }
    }

    @objc func delete(_ sender: Any?) { remove() }
    @objc func copy(_ sender: Any?) { write() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(delete(_:)): canRemove() && !selectedRowIndexes.isEmpty
        case #selector(copy(_:)): !selectedRowIndexes.isEmpty
        default: true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        _ = super.menu(for: event)
        // The table notes which row was clicked only when it has a menu of its own.
        let row = row(at: convert(event.locationInWindow, from: nil))
        clicked = row
        defer { clicked = nil }
        return makeMenu()
    }

    private var clicked: Int?
    override var clickedRow: Int { clicked ?? super.clickedRow }

    /// Buttons in the header work with the first click.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
}

final class SongRowBackground: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let colour = isEmphasized ? NSColor.controlAccentColor.withAlphaComponent(0.35) : NSColor.labelColor.withAlphaComponent(0.12)
        colour.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 20, dy: 1), xRadius: 8, yRadius: 8).fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// What the listener wants of rows, read once for all of them.
@MainActor
struct RowLook {
    let height = Theme.rowHeight
    let shades = Settings.shared.bool("Look.ShadeRows")
    let covers = Settings.shared.bool("Look.RowCovers")
    let artist = Settings.shared.bool("Look.RowArtist")
    let album = Settings.shared.bool("Look.RowAlbum")
    let genre = Settings.shared.bool("Look.RowGenre")
    let year = Settings.shared.bool("Look.RowYear")
    let length = Settings.shared.bool("Look.RowLength")
    let corners = Theme.coverCorners(40)
    /// Every row keeps the room that the fullest one needs for its logos, so that the columns line up.
    let logos: CGFloat

    init(_ songs: [Entry]) {
        let most = ServiceLogos.most(songs.lazy.map { $0.source ?? 0 })
        let some = Settings.shared.bool("Look.ServiceLogos") && Streaming.hasKeptSessions ? 1 : 0
        logos = ServiceLogos.width(max(most, some))
    }
}

/// One song: its cover or number, then as many of its details as there is room for.
final class SongRow: NSView {
    enum Playing { case no, playing, paused }

    private let shade = FillView(corners: 8)
    let cover = CoverView()
    private let number = label("", 13, .regular, .secondaryLabelColor)
    private let scrim = FillView(.black.withAlphaComponent(0.5))
    private let bars = PlayingBars()
    private let title = label("", 13, .medium)
    private let artist = LinkField()
    private let album = LinkField()
    private let genre = label("", 12, .regular, .secondaryLabelColor)
    private let year = label("", 12, .regular, .secondaryLabelColor)
    private let length = label("", 12, .regular, .secondaryLabelColor)
    private let logos = ServiceLogos()
    private lazy var button: IconButton = {
        let made = IconButton("play.fill", "Play", side: 30, points: 14) { [weak self] in self?.play() }
        made.isHidden = true
        made.frame = NSRect(x: 0, y: 0, width: 30, height: 30)
        addSubview(made)
        return made
    }()
    private var numbered = false
    private var logoRoom: CGFloat = 0
    private var hovered = false { didSet { if hovered != oldValue { showPlaying() } } }
    var play: () -> Void = {}
    var openArtist: (Entry) -> Void = { _ in }, openAlbum: (Entry) -> Void = { _ in }
    var playing = Playing.no { didSet { showPlaying() } }

    init() {
        super.init(frame: .zero)
        cover.pictureSize = .row
        number.alignment = .center
        length.alignment = .right
        length.font = Typeface.digits(12, .regular)
        for view in [shade, cover, scrim, number, bars, title, artist, album, genre, year, length, logos] { addSubview(view) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// After the page has been shown another way, as of a card.
    func comeIn(after delay: Double, withCover: Bool) {
        if withCover { return CoverFlights.appear(self, after: delay + 0.04) }
        for words in parts where words !== cover { CoverFlights.appear(words, after: delay + 0.12) }
    }

    private var parts: [NSView] { [shade, cover, number, title, artist, album, genre, year, length, logos] }

    func show(_ song: Entry, number track: Int?, shaded: Bool, _ look: RowLook) {
        for view in [self] + parts { CoverFlights.rest(view) }
        hovered = false
        numbered = track != nil
        logoRoom = look.logos
        shade.colour = shaded && look.shades ? Theme.rowShade : nil
        title.stringValue = song.title
        artist.stringValue = song.artist
        artist.isHidden = !look.artist || song.artist.isEmpty
        artist.open = { [weak self] in self?.openArtist(song) }
        album.stringValue = song.album
        album.isHidden = numbered || !look.album
        album.open = { [weak self] in self?.openAlbum(song) }
        genre.stringValue = song.genre
        genre.isHidden = !look.genre
        year.stringValue = song.year > 0 ? String(song.year) : ""
        year.isHidden = !look.year
        length.stringValue = song.durationMs > 0 ? Format.time(song.durationMs) : ""
        length.isHidden = !look.length
        number.stringValue = track.map { $0 > 0 ? String($0) : "–" } ?? ""
        cover.symbol = song.isVideo ? "film" : "music.note"
        cover.corners = look.corners
        scrim.corners = look.corners
        cover.isHidden = numbered || !look.covers
        if !cover.isHidden { cover.show(song.art) }
        logos.show(song.source ?? 0)
        setAccessibilityLabel([song.title, song.artist, song.album, length.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
    }

    private func showPlaying() {
        let on = playing != .no
        title.textColor = on ? Theme.accentForWords : .labelColor
        title.font = Typeface.font(13, on ? .semibold : .medium)
        let asks = hovered
        if asks || button.superview != nil { button.isHidden = !asks }
        bars.isHidden = !on || asks
        bars.isRunning = playing == .playing && !asks
        number.isHidden = on || asks
        scrim.isHidden = cover.isHidden || !(on || asks)
        bars.colour = cover.isHidden ? Theme.accentForWords : .white
        if asks { button.tint = cover.isHidden ? .controlInk : .white }
        setAccessibilityValue(on ? "Playing" : nil)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsLayout = true
    }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func layout() {
        super.layout()
        shade.frame = NSRect(x: 20, y: 1, width: bounds.width - 40, height: bounds.height - 2)
        let middle = bounds.height / 2
        var left: CGFloat = 72
        let side = min(bounds.height - 12, 44)
        var spot = NSRect(x: 26, y: middle - 10, width: 36, height: 20)
        if numbered {
            number.frame = NSRect(x: 26, y: middle - 8, width: 36, height: 17)
        } else if !cover.isHidden {
            cover.frame = NSRect(x: 28, y: middle - side / 2, width: side, height: side)
            spot = cover.frame
            left = 28 + side + 12
        }
        bars.frame = spot
        scrim.frame = spot
        if hovered { button.frame = NSRect(x: spot.midX - 15, y: spot.midY - 15, width: 30, height: 30) }
        var right = bounds.width - 32
        func column(_ view: NSView, _ width: CGFloat, from least: CGFloat) {
            guard !view.isHidden else { return }
            guard bounds.width > least else { view.frame = .zero; return }
            right -= width
            view.frame = NSRect(x: right, y: middle - 8, width: width - 14, height: 16)
        }
        if !length.isHidden {
            right -= 56
            length.frame = NSRect(x: right, y: middle - 8, width: 56, height: 16)
            right -= 14
        }
        if logoRoom > 0 {
            right -= logoRoom + 8
            logos.frame = NSRect(x: right, y: middle - 8, width: logos.width, height: 16)
        }
        column(year, 60, from: 640)
        column(genre, bounds.width * 0.15, from: 860)
        column(album, bounds.width * 0.26, from: 600)
        let width = max(right - left - 12, 40)
        if artist.isHidden {
            title.frame = NSRect(x: left, y: middle - 8, width: width, height: 17)
        } else {
            title.frame = NSRect(x: left, y: middle - 17, width: width, height: 17)
            artist.frame = NSRect(x: left, y: middle + 1, width: min(artist.intrinsicContentSize.width + 4, width), height: 16)
        }
    }
}

/// Words that lead somewhere, and look like any others until the pointer is on them.
final class LinkField: NSTextField {
    var open: () -> Void = {}
    private let resting: NSColor

    init(_ colour: NSColor = .secondaryLabelColor) {
        resting = colour
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        font = Typeface.font(12)
        textColor = colour
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { textColor = .controlInk }
    override func mouseExited(with event: NSEvent) { textColor = resting }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    /// A click opens it. A drag, or a click that chooses, is for the list.
    override func mouseDown(with event: NSEvent) {
        var above = superview
        while let view = above, !(view is NSTableView) { above = view.superview }
        let plain = event.modifierFlags.intersection([.command, .shift, .control]).isEmpty
        guard plain, let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]), next.type == .leftMouseUp else {
            above?.mouseDown(with: event)
            return
        }
        open()
    }
}

final class SongsPage: SongListPage {
    private let arranged = Arrangement.of(.songs)
    private var turn = 0
    override var arrangement: Arrangement? { arranged }

    override func loadView() {
        setHeader(PageHeader("Songs", page: "songs", symbol: "music.note", tools: [[
            ToolItem("Play All", "play") { [weak self] in Player.shared.play(self?.paths ?? []) },
            ToolItem("Shuffle", "shuffle") { [weak self] in Player.shared.play(self?.paths ?? [], shuffled: true) },
        ]], arrangement: arranged))
        super.loadView()
        arranged.changed = { [weak self] in
            self?.pageHeader?.refresh()
            self?.reload()
        }
    }

    override func reload() {
        turn += 1
        let turn = turn, sort = arranged.sort, scope = arranged.scope, by = arranged.group, down = arranged.groupsDescend
        Task {
            let found = await Library.shared.ask { catalog in
                let songs = catalog.entries(.songs, sort: sort, scope: scope)
                return (songs, Groups.make(songs, by: by, section: .songs, descending: down), catalog.choices(.songs))
            }
            guard turn == self.turn else { return }
            arranged.choices = found?.2 ?? arranged.choices
            pageHeader?.refresh()
            show(found?.0 ?? [], groups: found?.1.groups ?? [], letters: found?.1.letters ?? [], empty: arranged.isFiltered ? noMatches(arranged) : noMusic())
        }
    }
}
