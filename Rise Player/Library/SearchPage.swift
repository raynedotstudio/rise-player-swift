import AppKit

/// Results from somewhere other than the library, such as a service's whole catalogue. The part that knows it
/// sets `find`, and answers with the kinds it has something of.
@MainActor
enum OnlineSearch {
    struct Found {
        /// `songs`, `albums`, `artists`, `videos` or `playlists`.
        var kind: String
        /// Whose they are, as in “Songs on Apple Music”.
        var service: String
        var items: [GridItem]
    }

    /// The words, and `all` or the one kind that is wanted.
    static var find: ((String, String) async -> [Found])?
    /// What a service has to offer before anything is searched for.
    static var start: (() async -> [GridSection])?
}

/// What to look at before anything is searched for, and then what was found.
final class SearchPage: GridPage, Finds, NSSearchFieldDelegate {
    private var query: String
    private var genre: String?
    /// The field of the toolbar.
    private let searchTool = NSSearchToolbarItem(itemIdentifier: .init("Page.Search"))
    private let field = NSSearchField()
    /// A genre is a page about one thing too.
    var findsIn: String? { genre == nil ? nil : "Genre" }
    private var wanted = Wanted()
    private var filter = "all"
    private var sort = Sort(by: "title")
    private var turn = 0
    private var online: [OnlineSearch.Found] = []
    private var onlineFor = ""
    private var searching: Task<Void, Never>?

    private static let kinds: [(String, String)] = [("all", "All"), ("songs", "Songs"), ("albums", "Albums"), ("artists", "Artists"), ("videos", "Videos"), ("playlists", "Playlists")]
    private lazy var kindControl: NSSegmentedControl = {
        let made = NSSegmentedControl(labels: Self.kinds.map(\.1), trackingMode: .selectOne, target: self, action: #selector(pickKind(_:)))
        made.selectedSegment = 0
        made.setAccessibilityLabel("Kinds of results")
        made.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return made
    }()
    private lazy var sortTool: ToolMenu = {
        let choices = [("title", "Title"), ("album", "Album"), ("artist", "Main Artist"), ("genre", "Genre"), ("year", "Release Year"), ("created", "Date Added")]
        return ToolMenu("Sort", "arrow.up.arrow.down") { [weak self] in
            guard let self else { return [] }
            return choices.map { by, title in ActionItem(title, on: self.sort.by == by) { self.choose(Sort(by: by, descending: self.sort.descending)) } } + [
                .separator(), ActionItem("Ascending", on: !self.sort.descending) { self.choose(Sort(by: self.sort.by)) },
                ActionItem("Descending", on: self.sort.descending) { self.choose(Sort(by: self.sort.by, descending: true)) },
            ]
        }
    }()
    private lazy var leaveButton = commandButton("Back to Search", "chevron.left") { [weak self] in self?.browse(nil) }
    private lazy var shuffleTool = ToolItem("Shuffle", "shuffle") { [weak self] in
        guard let genre = self?.genre else { return }
        Task {
            var scope = Scope()
            scope.filter.genre = genre
            let songs = await Library.shared.ask { [scope] in $0.entries(.songs, sort: nil, scope: scope) } ?? []
            Player.shared.play(songs.compactMap(\.paths.first), shuffled: true)
        }
    }

    init(_ query: String) {
        self.query = query
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        field.placeholderString = "Artists, Songs, Albums and More"
        field.setAccessibilityLabel("Search")
        field.stringValue = query
        field.delegate = self
        field.target = self
        field.action = #selector(typed)
        setHeader(PageHeader("Search", page: "search", symbol: "magnifyingglass", tools: [[shuffleTool, sortTool], [searchTool]]))
        searchTool.searchField = field
        searchTool.preferredWidthForSearchField = 260
        searchTool.label = "Search"
        super.loadView()
        NotificationCenter.default.addObserver(self, selector: #selector(settingChanged(_:)), name: .settingChanged, object: nil)
    }

    @objc private func settingChanged(_ note: Notification) {
        if note.object as? String == "Search.Recent", !isSearching { reload() }
    }

    private var isSearching: Bool { genre != nil || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: The field

    /// Ready to be typed in, with what is there chosen.
    func begin() {
        if genre != nil { browse(nil) }
        searchTool.beginSearchInteraction()
        if field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
    }

    func controlTextDidChange(_ obj: Notification) { typed() }
    @objc private func typed() { RootViewController.current?.go(.search(field.stringValue)) }

    func controlTextDidEndEditing(_ obj: Notification) { record() }

    private func record() {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { _ = Settings.shared.call("searches.record", ["search": query]) }
    }

    /// Return leaves the field for the results, and Escape searches for nothing.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)) where !field.stringValue.isEmpty: view.window?.makeFirstResponder(grid)
        case #selector(NSResponder.cancelOperation(_:)):
            if textView.string.isEmpty { view.window?.makeFirstResponder(grid) }
            field.stringValue = ""
            typed()
        default: return false
        }
        return true
    }

    /// Looks among what there is of a genre.
    func find(_ text: String) {
        let new = Wanted(text)
        guard new != wanted else { return }
        wanted = new
        reload()
    }

    func search(_ text: String) {
        if field.stringValue != text { field.stringValue = text }
        guard text != query || genre != nil else { return }
        let wasGenre = genre != nil
        query = text
        genre = nil
        wanted = Wanted()
        if wasGenre { RootViewController.current?.findChanged() }
        // What is typed is looked for once it rests, as every letter would ask for the whole library.
        searching?.cancel()
        searching = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            if !Task.isCancelled { self?.reload() }
        }
    }

    private func browse(_ name: String?) {
        genre = name
        wanted = Wanted()
        filter = "all"
        kindControl.selectedSegment = 0
        goTo(0)
        reload()
        RootViewController.current?.findChanged()
    }

    @objc private func pickKind(_ sender: NSSegmentedControl) { pick(Self.kinds[sender.selectedSegment].0) }

    private func pick(_ kind: String) {
        filter = kind
        kindControl.selectedSegment = Self.kinds.firstIndex { $0.0 == kind } ?? 0
        goTo(0)
        reload()
    }

    private func choose(_ new: Sort) {
        sort = new
        reload()
    }

    private func dress() {
        pageHeader?.text = genre ?? "Search"
        hide(searchTool, genre != nil)
        hide(shuffleTool, genre == nil)
        // Among everything the best comes first, and in a genre there is no best.
        hide(sortTool, !isSearching || filter == "all" && genre == nil)
        guard isSearching else {
            pageHeader?.extra = nil
            return
        }
        let row = stack(.horizontal, 8, genre == nil ? [kindControl] : [leaveButton, kindControl])
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        pageHeader?.extra = row
    }

    override func reload() {
        turn += 1
        dress()
        if let genre { showGenre(genre) } else if isSearching { showFound() } else { showStart() }
    }

    override func looksChanged() {
        pageHeader?.refresh()
        reload()
    }

    /// Something that was found counts as searched for once it is opened.
    private func remembering(_ item: GridItem) -> GridItem {
        var item = item
        let open = item.open, query = query
        item.open = {
            _ = Settings.shared.call("searches.record", ["search": query])
            open()
        }
        return item
    }

    // MARK: Found

    private func items(_ kind: String, _ entries: [Entry]) -> [GridItem] {
        switch kind {
        case "albums": entries.map { .album($0) }
        case "artists": entries.map(GridItem.artist)
        case "videos": entries.map { .video($0, in: entries.flatMap(\.paths)) }
        default: entries.map(GridItem.song)
        }
    }

    private static func style(_ kind: String) -> GridItem.Style {
        kind == "songs" ? .row : kind == "artists" ? .round : kind == "videos" ? .wide : .card
    }

    private static func title(_ kind: String) -> String { kinds.first { $0.0 == kind }?.1 ?? "" }

    private func showFound() {
        let turn = turn, query = query.trimmingCharacters(in: .whitespaces), filter = filter, sort = filter == "all" ? nil : sort
        if onlineFor != query + filter { online = [] }
        Task {
            let found = await Library.shared.ask { catalog in
                (filter == "playlists" ? [] : catalog.search(query, filter: filter, sort: sort), catalog.kinds(for: query))
            } ?? ([], [])
            guard turn == self.turn else { return }
            let summaries = filter == "all" || filter == "playlists" ? Playlists.summaries().filter { $0.playlist.name.localizedStandardContains(query) } : []
            var own: [(kind: String, items: [GridItem])] = found.0.map { ($0.0.rawValue, items($0.0.rawValue, $0.1)) }
            if !summaries.isEmpty {
                own.append(("playlists", summaries.map { .playlist($0, covers: $0.playlist.coverPath == nil ? Playlists.covers(of: Playlists.entries($0.playlist)) : [], details: [.tracks]) }))
            }
            // A kind with nothing in it can't be chosen. All of nothing is still a choice.
            let has = Set(found.1 + (Playlists.all().contains { $0.name.localizedStandardContains(query) } ? ["playlists"] : []) + online.map(\.kind))
            for (place, kind) in Self.kinds.enumerated() { kindControl.setEnabled(kind.0 == "all" || kind.0 == filter || has.contains(kind.0), forSegment: place) }
            showSections(own)
            askOnline(query, filter)
            // Reading the lyrics takes a while the first time, so what they add comes after.
            if await Library.shared.ask({ $0.readLyrics() }) == true, turn == self.turn { showFound() }
        }
    }

    private func askOnline(_ query: String, _ filter: String) {
        guard let find = OnlineSearch.find, onlineFor != query + filter else { return }
        onlineFor = query + filter
        let turn = turn
        Task {
            let found = await find(query, filter)
            guard turn == self.turn else { return }
            online = found
            if !found.isEmpty { showFound() }
        }
    }

    private struct Part: Decodable { var category: String; var isOnline: Bool; var take: Int; var hasMore: Bool }

    private func showSections(_ own: [(kind: String, items: [GridItem])]) {
        func counts(_ all: [(String, Int)]) -> [JSON] { all.map { ["category": $0.0, "count": $0.1] } }
        let args: JSON = ["filter": filter, "library": counts(own.map { ($0.kind, $0.items.count) }), "online": counts(online.map { ($0.kind, $0.items.count) })]
        let parts = (try? Core.decode([Part].self, Core.call("search.sections", args))) ?? []
        let isOverview = filter == "all"
        var top: GridItem?
        var topKind = ""
        if isOverview {
            // Those that are listed can be the best, the library's before a service's.
            var candidates: [(kind: String, isOnline: Bool, item: GridItem)] = []
            for part in parts { candidates += (list(part, own)?.items ?? []).prefix(part.take).map { (part.category, part.isOnline, $0) } }
            let named = candidates.map { ["category": $0.kind, "isOnline": $0.isOnline, "title": $0.item.title] as JSON }
            if let place = ((try? Core.call("search.top", ["query": query, "candidates": named])).flatMap(Core.object) as? NSNumber)?.intValue, candidates.indices.contains(place) {
                top = candidates[place].item
                topKind = String(Self.title(candidates[place].kind).dropLast())
            }
        }
        var sections: [GridSection] = []
        if var best = top {
            best.subtitle = [topKind, topKind == "Artist" ? "" : best.entry?.artist ?? best.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
            let songs = parts.first { $0.category == "songs" }
            let rows = songs.flatMap { list($0, own)?.items.prefix($0.take) }.map(Array.init) ?? []
            // It is not said twice when it is all there is.
            let beside = rows.count == 1 && rows[0].title == best.title && topKind == "Song" ? [] : rows
            sections.append(GridSection(title: "Top result", style: .top, items: ([best] + beside).map(remembering),
                                        action: songs?.hasMore == true ? ("Show All Songs", { [weak self] in self?.pick("songs") }) : nil))
        }
        let firstSongs = parts.firstIndex { $0.category == "songs" }
        for (place, part) in parts.enumerated() {
            guard let found = list(part, own), !(top != nil && place == firstSongs) else { continue }
            let title = found.service.map { "\(Self.title(part.category)) on \($0)" } ?? Self.title(part.category)
            sections.append(GridSection(title: isOverview || part.isOnline ? title : nil, style: Self.style(part.category), items: found.items.prefix(part.take).map(remembering),
                                        isStrip: isOverview && part.category != "songs",
                                        logo: found.service.flatMap { name in Service.allCases.first { $0.name == name } }.flatMap { ServiceLogo.image($0.rawValue, 18) },
                                        action: part.hasMore ? ("Show All", { [weak self] in self?.pick(part.category) }) : nil))
        }
        show(sections, empty: EmptyView("magnifyingglass", "No results", "Try a different search, or change the filter."))
    }

    private func list(_ part: Part, _ own: [(kind: String, items: [GridItem])]) -> (items: [GridItem], service: String?)? {
        if part.isOnline { return online.first { $0.kind == part.category }.map { ($0.items, $0.service) } }
        return own.first { $0.kind == part.category }.map { ($0.items, nil) }
    }

    // MARK: A genre

    private func showGenre(_ genre: String) {
        let turn = turn, filter = filter, sort = sort, wanted = wanted
        var scope = Scope()
        scope.filter.genre = genre
        let pickAll = { [weak self] (kind: String) in self?.pick(kind) ?? () }
        for (place, kind) in Self.kinds.enumerated() { kindControl.setEnabled(kind.0 != "playlists", forSegment: place) }
        Task { [scope] in
            let kinds: [Section] = [.songs, .albums, .artists, .videos].filter { filter == "all" || filter == $0.rawValue }
            let found = await Library.shared.ask { catalog in kinds.map { ($0.rawValue, catalog.entries($0, sort: sort, scope: scope).filter(wanted.fits)) } } ?? []
            guard turn == self.turn else { return }
            let isOverview = filter == "all"
            show(found.map { kind, entries in
                let limit = !isOverview ? entries.count : kind == "songs" ? 8 : 12
                return GridSection(title: Self.title(kind), style: Self.style(kind), items: items(kind, Array(entries.prefix(limit))), isStrip: isOverview && kind != "songs",
                                   action: entries.count > limit ? ("Show All", { pickAll(kind) }) : nil)
            }, empty: wanted.isEmpty ? EmptyView("magnifyingglass", "No results", "Try a different search, or change the filter.") : noneFound())
        }
    }

    // MARK: Before a search

    private static let colours: [(Int, Int)] = [
        (0x8B1FA9, 0x4B1D95), (0x0B6E99, 0x123F7A), (0xB3261E, 0x6D1236), (0x0F7B4F, 0x0B4A4A), (0xB4460F, 0x7A1F2B), (0x3B49C4, 0x232A7C),
        (0xA61E69, 0x5B1663), (0x4B6A12, 0x1F4A2B), (0x5B4FC9, 0x7A2A8C), (0x8A5A00, 0x6B2F12), (0x1B6F8A, 0x2A3E8F), (0x9C2C4F, 0x4A1F6E),
    ]

    private func showStart() {
        let turn = turn
        let recent = Settings.shared.bool("Privacy.ShowRecentMedia") ? Settings.shared.recent() : []
        let paths = recent.map(\.path)
        let browse = { [weak self] (name: String) in self?.browse(name) ?? () }
        Task {
            let found = await Library.shared.ask { catalog in (catalog.start(recent: paths), catalog.rows(for: Array(paths.prefix(16)))) }
            guard turn == self.turn else { return }
            let searches = Settings.shared.call("searches.recent") as? [String] ?? []
            let pills = searches.map { text in
                GridItem(title: text, subtitle: "", art: nil, symbol: "clock", open: { RootViewController.current?.go(.search(text)) }, play: nil,
                         menu: { NSMenu([ActionItem("Remove from Recent Searches", Icon.remove) { Self.forget(text) }]) })
            }
            let start = found?.0
            let genres = (start?.genres ?? []).enumerated().map { place, genre -> GridItem in
                let (from, to) = Self.colours[place % Self.colours.count]
                var item = GridItem(title: genre.name, subtitle: Format.count(genre.songCount, "song"), art: genre.sample.art, open: { browse(genre.name) })
                item.colours = [NSColor(rgb: from), NSColor(rgb: to)]
                return item
            }
            var searchSection = GridSection(title: "Recent searches", style: .row, items: pills, action: ("Clear", { Self.forget(nil) }))
            searchSection.isCompact = true
            let sections = [
                searchSection,
                GridSection(title: "Recently played", style: .card, items: (found?.1 ?? []).map(GridItem.song), size: .small, isStrip: true),
                GridSection(title: "Browse by genre", style: .tile, items: genres),
                GridSection(title: "Artists for today", style: .round, items: (start?.artists ?? []).map(GridItem.artist), size: .small, isStrip: true),
                GridSection(title: "Recently added", style: .card, items: (start?.added ?? []).map { .album($0) }, size: .small, isStrip: true),
                GridSection(title: "Rediscover your albums", style: .card, items: (start?.albums ?? []).map { .album($0) }, size: .small, isStrip: true),
            ]
            let empty = { EmptyView("magnifyingglass", "Start searching", "Search for songs, albums, artists, videos and playlists in your library.") }
            show(sections, empty: empty())
            guard let more = await OnlineSearch.start?(), !more.isEmpty, turn == self.turn else { return }
            show(sections + more, empty: empty())
        }
    }

    private static func forget(_ text: String?) {
        _ = Settings.shared.call("searches.forget", ["search": text ?? NSNull()])
        NotificationCenter.default.post(name: .settingChanged, object: "Search.Recent")
    }
}
