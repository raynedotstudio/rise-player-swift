import AppKit

final class AlbumPage: HeroPage {
    private var album: Entry
    private var notes: String?
    private struct More: Decodable { var library: [Entry]; var service: [OnlineAlbum] }
    private var videos: [OnlineItem] = [], elsewhere: [OnlineAlbum] = []
    private var others: [Entry] = [], guests: [Entry] = []
    private var isInLibrary = true
    private var asked: String?
    private var info: NSButton!
    private var credits: ServiceInfo.Credits?
    /// The page of all of it, where the library has only some of its songs.
    private var whole: OnlineItem?
    override var findsIn: String? { "Album" }

    init(_ album: Entry) {
        self.album = album
        super.init(nibName: nil, bundle: nil)
        isAlbum = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        info = commandButton("Info", "info.circle") { [weak self] in
            guard let self, let notes else { return }
            ReadingView.open(album.title, notes, from: info)
        }
        info.isHidden = true
        let more = moreButton { [weak self] in
            guard let self else { return nil }
            let album = album
            return Actions.menu([album], play: { Actions.play([album]) }, in: .page)
        }
        let share = PullButton("Share", "square.and.arrow.up") { [weak self] in
            guard let album = self?.album else { return [] }
            return OnlineLinks.services.map { id, title in ActionItem(title) { OnlineLinks.share(service: id, kind: "albums", title: album.title, artist: album.artist, path: nil) }.logo(id) }
        }
        share.isHidden = !Streaming.isOn
        hero = HeroView(round: false, symbol: "square.stack", buttons: buttons(extra: [share, info, more])) { [weak self] in
            guard let artist = self?.album.artist, !artist.isEmpty else { return }
            Actions.openArtist(artist)
        }
        header("Tracks")
        super.loadView()
    }

    override func reload() {
        let album = album
        Task {
            let found = await Library.shared.ask { catalog -> (Entry, [Entry], [Entry], [Entry]) in
                // Its tags may have been changed, and then it is the album its songs are on now.
                let now = catalog.album(afterEditing: album.paths, title: album.title) ?? album
                let songs = catalog.songs(ofAlbum: now.paths)
                let others = catalog.entries(.albums, sort: Sort(by: "year", descending: true), artist: now.artist).filter { $0.title != now.title }
                let guests = catalog.guests(on: songs, by: now.artist).prefix(24)
                return (now, songs, others, guests.isEmpty ? [] : catalog.people(Array(guests)))
            }
            guard let (now, songs, others, guests) = found else { return }
            self.album = now
            hero.show(art: now.art)
            follow(art: now.art)
            tell()
            let length = songs.reduce(0) { $0 + $1.durationMs }
            let year = now.year > 0 ? String(now.year) : ""
            let stars = now.rating.map { $0 > 0 ? Format.stars($0) : "" } ?? ""
            facts = [year, now.genre, Format.count(songs.count, "track"), Format.length(length), stars].filter { !$0.isEmpty }.joined(separator: " · ")
            tell()
            (self.others, self.guests) = (others, guests)
            hero.logos.show(now.source ?? 0)
            pile(songs)
            show(songs, empty: noMusic())
            Task { await readCredits() }
            await readService(songs)
            guard let text = await OnlineInfo.shared.notes(on: now.title, by: now.artist), !text.isEmpty else { return }
            notes = text
            info.isHidden = false
            tell()
        }
    }

    private func readService(_ songs: [Entry]) async {
        let key = album.title + "\n" + album.artist, album = album
        guard asked != key, Streaming.isOn, Streaming.isOnline else { return }
        asked = key
        let args: JSON = ["title": album.title, "artist": album.artist]
        async let films = Streaming.shared.ask([OnlineItem].self, "albumVideos", args.merging(["paths": album.paths]) { $1 })
        async let more = Streaming.shared.ask(More.self, "moreAlbums", args.merging(["url": NSNull()]) { $1 }, with: .some(Library.shared.current()))
        videos = await films ?? []
        elsewhere = await more?.service ?? []
        if !videos.isEmpty || !elsewhere.isEmpty {
            pile()
            show(self.songs, empty: noMusic())
        }
        if let video = await LivingCovers.album(album.title, artist: album.artist, pixels: 480) {
            hero.show(video: video)
            if Settings.shared.bool("Look.AlbumTint") { hero.show(header: await LivingCovers.header(album: album.title, artist: album.artist, path: album.paths.first) ?? video) }
        }
    }

    private func readCredits() async {
        let album = album
        guard let page = await ServiceInfo.album(album.title, artist: album.artist, song: songs.first?.title), album.title == self.album.title else { return }
        let isNew = credits?.lines != page.credits?.lines
        credits = page.credits
        // Its page may not tell how many songs there are, and the search does.
        if let same = page.same, case let count = page.credits?.count ?? same.trackCount, count > songs.count, !songs.isEmpty {
            whole = await OnlineLinks.whole(same)
        } else {
            whole = nil
        }
        guard isNew || whole != nil else { return }
        pile()
        show(songs, empty: noMusic())
    }

    private func pile(_ listed: [Entry]? = nil) {
        let songs = listed ?? songs
        let length = songs.reduce(0) { $0 + $1.durationMs }
        let lines = [credits?.day, songs.isEmpty ? nil : [Format.count(songs.count, "song"), Format.length(length)].filter { !$0.isEmpty }.joined(separator: ", ")].compactMap { $0 } + (credits?.rights ?? [])
        let under = AlbumCredits(lines, width: table.bounds.width, whole: whole.map { item in { Online.open(item) } })
        let isOwn = elsewhere.isEmpty || isInLibrary && !others.isEmpty
        var beside: [NSView] = []
        if !elsewhere.isEmpty, !others.isEmpty {
            let whose = NSSegmentedControl(labels: ["In Library", "Not in Library"], trackingMode: .selectOne, target: nil, action: nil)
            whose.selectedSegment = isOwn ? 0 : 1
            whose.act { [weak self, unowned whose] in
                guard let self else { return }
                isInLibrary = whose.selectedSegment == 0
                pile()
                show(songs, empty: noMusic())
            }
            beside = [whose]
        }
        let albums: [GridItem] = isOwn ? others.map { .album($0, subtitle: $0.year > 0 ? String($0.year) : $0.artist) } : elsewhere.map { album in
            var card = GridItem.online(OnlineItem(album))
            if album.year > 0 { card.subtitle = String(album.year) }
            return card
        }
        footer([under.isEmpty ? nil : under, videos.isEmpty ? nil : Shelf("Music videos", videos.map { .online($0, in: videos) }, .wide),
                guests.isEmpty ? nil : Shelf("Featured artists", guests.map(GridItem.artist), .round),
                albums.isEmpty ? nil : Shelf("More albums by this artist", albums, beside: beside)].compactMap { $0 })
    }

    private var facts = ""

    private func tell() {
        hero.set(title: album.title, link: album.artist, details: facts, description: notes.map { ReadingView.styled($0).string.replacingOccurrences(of: "\n", with: " ") })
    }
}

extension Catalog {
    /// The artists of the library with these names, in this order.
    func people(_ names: [String]) -> [Entry] {
        var known: [String: Entry] = [:]
        for artist in entries(.artists) { known[artist.title.lowercased()] = artist }
        return names.compactMap { known[$0.lowercased()] }
    }
}

final class PlaylistPage: HeroPage {
    private var playlist: Playlist
    private var files: [String] = []
    private var turn = 0
    override var tintSetting: String { "Look.PlaylistTint" }
    override var canArrange: Bool { true }
    override var findsIn: String? { "Playlist" }
    override var canRemove: Bool { true }
    override var paths: [String] { files }
    /// Changes are written one after the other, off the main thread, as every one writes the file anew.
    private static let writing = DispatchQueue(label: "studio.rayne.rise.playlists", qos: .userInitiated)

    init(_ playlist: Playlist) {
        self.playlist = playlist
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let more = moreButton { [weak self] in (self?.playlist).map { Actions.menu(for: $0, in: .page) } }
        hero = HeroView(round: false, symbol: "music.note.list", buttons: buttons(extra: [more]))
        header("Tracks")
        super.loadView()
    }

    override func reload() {
        turn += 1
        let turn = turn, old = playlist
        Task {
            // Once what was changed here is written, or the page would go back for a moment.
            let (playlist, files) = await withCheckedContinuation { answer in
                Self.writing.async {
                    let now = Playlists.all().first { $0.filePath == old.filePath } ?? old
                    answer.resume(returning: (now, Playlists.entries(now)))
                }
            }
            // One row for every entry, also for a file the library does not have.
            let found = await Library.shared.ask { catalog -> ([Entry], [Entry]) in
                let songs = catalog.rows(for: files)
                return (songs, catalog.people(Array(catalog.artists(in: songs).prefix(24))))
            }
            guard turn == self.turn else { return }
            let (songs, artists) = found ?? ([], [])
            self.playlist = playlist
            self.files = files
            let covers = Playlists.covers(of: files)
            hero.show(grid: songs)
            if let picture = playlist.coverPath { hero.show(art: files.first, picture: picture) } else if covers.count > 1 { hero.show(collage: covers) } else { hero.show(art: files.first) }
            follow(art: files.first)
            tell(songs)
            footer(artists.isEmpty ? [] : [Shelf("Featured artists", artists.map(GridItem.artist), .round)])
            show(songs, empty: self.empty)
            if playlist.coverPath == nil, let video = await LivingCovers.first(of: songs, pixels: 480), turn == self.turn { hero.show(video: video) }
        }
    }

    private var empty: NSView { EmptyView("music.note.list", "This playlist is empty", "Add songs from their menu, or drag them onto the playlist in the sidebar.") }

    private func tell(_ songs: [Entry]) {
        hero.set(title: playlist.name, link: nil, details: [Format.count(songs.count, "track"), Format.length(songs.reduce(0) { $0 + $1.durationMs })].joined(separator: " · "), description: playlist.description)
    }

    // MARK: Changing it

    private static func write(_ change: @escaping () throws -> Void) {
        writing.async {
            do { try change() } catch {
                let why = error.localizedDescription
                DispatchQueue.main.async { Notices.show("Couldn’t change the playlist", why, symbol: "exclamationmark.triangle") }
            }
        }
    }

    /// Shows the list as it will be, before it is written.
    private func show(order: [Int]) {
        turn += 1
        let songs = order.map { self.songs[$0] }
        files = order.map { files[$0] }
        tell(songs)
        show(songs, empty: empty)
    }

    private func remove(_ indexes: [Int]) {
        guard !indexes.isEmpty else { return }
        let gone = indexes.sorted().map { (index: $0, path: files[$0]) }, playlist = playlist
        let out = Set(indexes)
        show(order: files.indices.filter { !out.contains($0) })
        let remove = { Self.write { try Playlists.removeEntries(gone.map(\.index), of: playlist) } }
        remove()
        Actions.undoable("Remove from Playlist", back: { Self.write { try Playlists.insert(gone, into: playlist) } }, again: remove)
    }

    override func removeSelected() { remove(selected) }

    override func arrange(_ chosen: [Int], before place: Int) {
        let moved = Set(chosen)
        let order = files.indices.filter { $0 < place && !moved.contains($0) } + chosen + files.indices.filter { $0 >= place && !moved.contains($0) }
        guard order != Array(files.indices) else { return }
        let playlist = playlist
        var back = order
        for (now, before) in order.enumerated() { back[before] = now }
        show(order: order)
        let first = order.firstIndex(of: chosen[0]) ?? 0
        select(songs: first..<first + chosen.count)
        let move = { Self.write { try Playlists.arrange(order, of: playlist) } }
        move()
        Actions.undoable("Move Songs", back: { [back] in Self.write { try Playlists.arrange(back, of: playlist) } }, again: move)
    }

    override func rowActions(_ indexes: [Int]) -> (arrange: [NSMenuItem], remove: NSMenuItem?) {
        let sorted = indexes.sorted()
        guard let first = sorted.first, let last = sorted.last else { return ([], nil) }
        let up = ActionItem("Move Up", Icon.up) { [weak self] in self?.arrange(sorted, before: first - 1) }
        // Among those that are found, neither would show where they go.
        up.isEnabled = first > 0 && wanted.isEmpty
        let down = ActionItem("Move Down", Icon.down) { [weak self] in self?.arrange(sorted, before: last + 2) }
        down.isEnabled = last < files.count - 1 && wanted.isEmpty
        return ([up, down], ActionItem("Remove from Playlist", Icon.remove) { [weak self] in self?.remove(sorted) })
    }
}
