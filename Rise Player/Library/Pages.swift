import AppKit

@MainActor
extension GridItem {
    /// With no details named, a card says what suits most places.
    static func album(_ album: Entry, subtitle: String? = nil, details: Set<CardDetail> = []) -> GridItem {
        let play = { Actions.play([album]) }
        var item = GridItem(title: album.title, subtitle: subtitle ?? album.artist, art: album.art, symbol: "square.stack",
                            open: { RootViewController.current?.go(.album(album)) }, play: play, menu: { Actions.menu([album], play: play) })
        var facts: [String] = []
        if details.contains(.year), album.year > 0 { facts.append(String(album.year)) }
        if details.contains(.tracks) { facts.append(Format.count(album.trackCount, "track")) }
        if details.contains(.runtime), album.durationMs > 0 { facts.append(Format.length(album.durationMs)) }
        if details.contains(.rating), let rating = album.rating, rating > 0 { facts.append(Format.stars(rating)) }
        item.detail = facts.joined(separator: " · ")
        item.source = album.source ?? 0
        item.entry = album
        item.files = album.paths
        item.page = .album(album)
        return item
    }

    static func artist(_ artist: Entry) -> GridItem { .artist(artist, details: [.tracks]) }

    static func artist(_ artist: Entry, details: Set<CardDetail>) -> GridItem {
        let play = { Player.shared.play(artist.paths) }
        var item = GridItem(title: artist.title, subtitle: details.contains(.tracks) ? Format.count(artist.trackCount, "track") : "", art: artist.art, symbol: "music.microphone",
                            open: { RootViewController.current?.go(.artist(artist.title)) }, play: play, menu: { Actions.menu([artist], play: play) })
        item.picture = OnlineInfo.shared.keptPicture(of: artist.title)
        item.logo = details.contains(.logo) ? artist.title : nil
        item.source = artist.source ?? 0
        item.entry = artist
        item.files = artist.paths
        item.page = .artist(artist.title)
        return item
    }

    static func video(_ video: Entry, in all: [String], showsLength: Bool = true) -> GridItem {
        let play = { Player.shared.play(all, at: all.firstIndex(of: video.paths.first ?? "") ?? 0) }
        var item = GridItem(title: video.title, subtitle: showsLength && video.durationMs > 0 ? Format.time(video.durationMs) : "", art: video.art, symbol: "film",
                            open: play, play: play, menu: { Actions.menu([video], play: play) })
        item.source = video.source ?? 0
        item.entry = video
        item.files = video.paths
        return item
    }

    static func song(_ song: Entry) -> GridItem {
        let play = { Player.shared.play(song.paths) }
        var item = GridItem(title: song.title, subtitle: [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · "), art: song.art,
                            open: play, play: play, menu: { Actions.menu([song], play: play) })
        item.source = song.source ?? 0
        item.entry = song
        item.files = song.paths
        return item
    }

    static func playlist(_ summary: PlaylistSummary) -> GridItem { .playlist(summary, covers: [], details: [.tracks]) }

    static func playlist(_ summary: PlaylistSummary, covers: [String], details: Set<CardDetail>) -> GridItem {
        let playlist = summary.playlist
        var item = GridItem(title: playlist.name, subtitle: details.contains(.tracks) ? Format.count(summary.trackCount, "item") : "", art: nil,
                            picture: playlist.coverPath, symbol: Playlists.isFavourites(playlist) ? "star" : "music.note.list", collage: covers,
                            open: { RootViewController.current?.go(.playlist(playlist)) },
                            play: { Player.shared.play(Playlists.entries(playlist)) }, menu: { Actions.menu(for: playlist) })
        if details.contains(.runtime), summary.durationMs > 0 { item.detail = Format.length(summary.durationMs) }
        item.files = [playlist.filePath]
        item.page = .playlist(playlist)
        return item
    }
}

extension Format {
    static func stars(_ rating: Double) -> String {
        let full = Int(rating.rounded())
        return String(repeating: "★", count: min(max(full, 0), 5)) + String(repeating: "☆", count: min(max(5 - full, 0), 5))
    }
}

extension Playlists {
    /// The songs whose covers stand for a playlist: one from each folder, as the songs of an album share one.
    static func covers(of paths: [String]) -> [String] {
        var seen: Set<String> = [], found: [String] = []
        for path in paths.prefix(400) where found.count < 6 {
            if seen.insert((path as NSString).deletingLastPathComponent).inserted { found.append(path) }
        }
        return found
    }
}

final class HomePage: GridPage {
    private let arranged = Arrangement.home()
    override var arrangement: Arrangement? { arranged }
    private var turn = 0

    override func loadView() {
        setHeader(PageHeader("Home", page: "home", symbol: "house", buttons: [
            openButton(),
            commandButton("Clear Recently Played…", "clock.arrow.circlepath") { Actions.clearRecent() },
        ], ends: arranged.buttons()))
        super.loadView()
        arranged.changed = { [weak self] in
            self?.pageHeader?.refresh()
            self?.reload()
        }
        arranged.looksChanged = { [weak self] in self?.reload() }
    }

    private func openButton() -> NSView {
        let button = PullButton("folder", "Open files, a folder, an address or a disc") {
            [ActionItem("Open…", "folder") { Actions.open() }, ActionItem("Open Address…", "link") { Actions.openAddress() },
             ActionItem("Add Folder to Library…", "folder.badge.plus") { Actions.addFolder() }]
                + (Places.discs.isEmpty ? [] : [.separator()] + Places.discs.map { disc in ActionItem(disc.title, disc.symbol) { RootViewController.current?.go(.custom(disc)) } })
        }
        button.words = { "Open…" }
        button.bezelColor = .controlAccentColor
        return button
    }

    override func reload() {
        turn += 1
        let turn = turn
        var recent = Settings.shared.bool("Privacy.ShowRecentMedia") ? Settings.shared.recent() : []
        let sort = arranged.sort
        if sort.by != "recent" {
            let key = { (item: RecentItem) in sort.by == "artist" ? item.artist : item.title }
            recent.sort { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
        }
        if sort.descending { recent.reverse() }
        let shown = arranged.shown, paths = recent.map(\.path), size = arranged.size, layout = arranged.layout
        Task {
            let found = await Library.shared.ask { catalog in (catalog.rows(for: paths), Array(catalog.entries(.albums, sort: Sort(by: "created", descending: true)).prefix(14))) }
            guard turn == self.turn else { return }
            let rows = found?.0 ?? []
            let items = recent.enumerated().map { place, played -> GridItem in
                let play = { Player.shared.play([played.path]) }
                // The library may know more of it by now than when it was played.
                let entry = rows.indices.contains(place) ? rows[place] : nil
                var item = GridItem(title: played.title, subtitle: played.artist.isEmpty ? (played.isVideo ? "Video" : played.album) : played.artist, art: entry?.art ?? played.path,
                                    symbol: played.isVideo ? "film" : "music.note", open: play, play: play,
                                    menu: { entry.map { Actions.menu([$0], play: play, recent: true) } ?? NSMenu([ActionItem("Play", Icon.play, handler: play)]) })
                item.entry = entry
                item.files = [played.path]
                item.source = entry?.source ?? 0
                return item
            }
            func section(_ title: String, _ items: [GridItem]) -> GridSection {
                GridSection(title: title, style: .card, items: items, size: size, isHorizontal: layout == .horizontal, showsArt: shown.contains(.art), showsTitle: shown.contains(.title))
            }
            var sections = [section("Recently played", items)]
            // Cover Flow is one row, and that is what was played.
            if layout != .flow || items.isEmpty { sections.append(section("Recently added", (found?.1 ?? []).map { .album($0) })) }
            show(sections, empty: EmptyView("clock", "Nothing played yet", "Recently played music and videos appear here while Recently played is on in Settings.",
                                            button: Library.shared.folders.isEmpty ? addFolderButton() : nil))
        }
    }
}

extension Actions {
    static func clearRecent() {
        confirm("Clear recently played?", "The songs and videos themselves stay where they are. You can’t undo this.", "Clear") { Settings.shared.forgetRecent(nil) }
    }
}

/// All albums, artists or videos.
final class SectionPage: GridPage {
    private let section: Section
    private let arranged: Arrangement
    private var paths: [String] = []
    private var turn = 0
    override var arrangement: Arrangement? { arranged }

    init(_ section: Section) {
        self.section = section
        arranged = .of(section)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let (title, name) = [Section.albums: ("Albums", "square.stack"), .artists: ("Artists", "music.microphone"), .videos: ("All Videos", "film")][section] ?? ("", "")
        setHeader(PageHeader(title, page: section.rawValue, symbol: name, buttons: [
            commandButton("Shuffle", "shuffle", primary: true) { [weak self] in Player.shared.play(self?.paths ?? [], shuffled: true) },
            commandButton("Play All", "play") { [weak self] in Player.shared.play(self?.paths ?? []) },
        ], ends: arranged.buttons()))
        super.loadView()
        arranged.changed = { [weak self] in
            self?.pageHeader?.refresh()
            self?.reload()
        }
        arranged.looksChanged = { [weak self] in self?.reload() }
        if section == .artists { OnlineInfo.shared.picturesChanged = { [weak self] in self?.reload() } }
    }

    override func reload() {
        turn += 1
        let turn = turn, section = section, sort = arranged.sort, scope = arranged.scope, by = arranged.group, down = arranged.groupsDescend
        Task {
            let found = await Library.shared.ask { catalog in
                let entries = catalog.entries(section, sort: sort, scope: scope)
                return (entries, Groups.make(entries, by: by, section: section, descending: down), catalog.choices(section))
            }
            guard turn == self.turn else { return }
            let entries = found?.0 ?? [], groups = found?.1.groups ?? []
            arranged.choices = found?.2 ?? arranged.choices
            pageHeader?.refresh()
            let ordered = groups.isEmpty ? entries : groups.flatMap { $0.rows.map { entries[$0] } }
            paths = ordered.flatMap(\.paths)
            let shown = arranged.shown
            let all = paths
            let item = { (entry: Entry) -> GridItem in
                switch section {
                case .albums: .album(entry, details: shown)
                case .artists: .artist(entry, details: shown)
                default: .video(entry, in: all, showsLength: shown.contains(.duration))
                }
            }
            let style: GridItem.Style = section == .artists ? .round : section == .videos ? .wide : .card
            let part = { [arranged] (title: String?, rows: [Entry]) in
                GridSection(title: title, style: style, items: rows.map(item), size: arranged.size, isHorizontal: arranged.layout == .horizontal,
                            showsArt: shown.contains(.art) || shown.contains(.thumbnail), showsTitle: shown.contains(.title))
            }
            let sections = groups.isEmpty ? [part(nil, entries)] : groups.map { group in part(group.title, group.rows.map { entries[$0] }) }
            show(sections, jumps: groups.isEmpty ? nil : found?.1.letters ?? [], empty: arranged.isFiltered ? noMatches(arranged) : section == .videos
                ? EmptyView("film", "No videos yet", "Add folders to your library to watch your videos here.", button: addFolderButton()) : noMusic())
            if section == .artists { OnlineInfo.shared.findPictures(entries.map(\.title)) }
        }
    }
}

final class PlaylistsPage: GridPage {
    private let arranged = Arrangement.playlists()
    private var turn = 0
    override var arrangement: Arrangement? { arranged }

    override func loadView() {
        setHeader(PageHeader("Playlists", page: "playlists", symbol: "music.note.list", buttons: [
            commandButton("New Playlist…", "plus", primary: true) { Actions.newPlaylist() },
            commandButton("Import…", "square.and.arrow.down") { Actions.importPlaylist() },
        ], ends: arranged.buttons()))
        super.loadView()
        arranged.changed = { [weak self] in
            self?.pageHeader?.refresh()
            self?.reload()
        }
        arranged.looksChanged = { [weak self] in self?.reload() }
    }

    override func reload() {
        turn += 1
        let turn = turn, sort = arranged.sort, by = arranged.group, down = arranged.groupsDescend
        Task {
            // The files of all playlists are read for this.
            let (rows, covers, groups) = await Task.detached { () -> ([PlaylistSummary], [[String]], (groups: [RowGroup], letters: [JumpLetter])) in
                var rows = Playlists.summaries()
                let favourites = rows.filter { Playlists.isFavourites($0.playlist) }
                rows.removeAll { Playlists.isFavourites($0.playlist) }
                rows.sort { a, b in
                    if sort.by == "trackCount", a.trackCount != b.trackCount { return a.trackCount < b.trackCount }
                    return a.playlist.name.localizedStandardCompare(b.playlist.name) == .orderedAscending
                }
                if sort.descending { rows.reverse() }
                // The favourites lead, however the others go.
                rows = favourites + rows
                let entries = rows.map { Entry(title: $0.playlist.name, album: "", artist: "", genre: "", year: 0, trackNumber: 0, trackCount: $0.trackCount, createdMs: 0, modifiedMs: 0,
                                               durationMs: $0.durationMs, fileName: "", paths: [], isVideo: false) }
                return (rows, rows.map { $0.playlist.coverPath == nil ? Playlists.covers(of: Playlists.entries($0.playlist)) : [] },
                        Groups.make(entries, by: by, section: .artists, descending: down))
            }.value
            guard turn == self.turn else { return }
            let shown = arranged.shown
            let part = { [arranged] (title: String?, places: [Int]) in
                GridSection(title: title, style: .card, items: places.map { .playlist(rows[$0], covers: covers[$0], details: shown) }, size: arranged.size,
                            isHorizontal: arranged.layout == .horizontal, showsArt: shown.contains(.art), showsTitle: shown.contains(.title))
            }
            let sections = groups.groups.isEmpty ? [part(nil, Array(rows.indices))] : groups.groups.map { part($0.title, $0.rows) }
            show(sections, jumps: groups.groups.isEmpty ? nil : groups.letters,
                 empty: EmptyView("music.note.list", "No playlists yet", "Make one here, or import an M3U, M3U8, PLS or XSPF file.", button: commandButton("New Playlist…", "plus") { Actions.newPlaylist() }))
        }
    }
}
