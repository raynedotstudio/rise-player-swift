import AppKit

/// An artist: what the library has of them, joined with what the streaming service has, so that each album and song
/// is there once and plays from the library when it can.
final class ArtistPage: HeroPage {
    struct Catalogue: Decodable {
        var artist: OnlineArtist
        var latestRelease: OnlineItem?
        var topSongs, albums, singles, liveAlbums, compilations, appearsOn, playlists, musicVideos: [OnlineItem]
        var releases: [OnlineItem] { albums + singles + liveAlbums + compilations }
    }

    private struct Start: Decodable { var key: String; var start: Catalogue; var hasMore: Bool }
    struct AlbumSongs: Decodable { var album: OnlineItem; var songs: [OnlineItem] }
    private typealias Person = (name: String, entry: Entry?)

    /// What the library has.
    private struct Owned {
        var person: Entry?
        var albums: [Entry] = []
        var songs: [Entry] = []
        var related: [Person] = []
    }

    private let name: String
    /// Whose page it is on a service, when that is where it was opened.
    private let service: OnlineArtist?
    private let picture: String?
    private var owned = Owned()
    private var all: Catalogue?
    /// Every song of the service, once the listener looks at them.
    var listed: [AlbumSongs]?
    private var concerts: [UpcomingConcert] = []
    private var life: String?
    private var turn = 0
    private var isAsked = false, isReading = false, isReadingSongs = false
    private var isInLibrary = true
    private var info: NSButton!, station: NSButton!
    private var tracks: [OnlineTrack] = []
    private var shelves: [Shelf] = []
    private let wheel = NSProgressIndicator()
    private static let kept = "ArtistDiscography"
    static var showsSongs = Settings.shared.view(kept) == "songs" {
        didSet { Settings.shared.keep(view: kept, showsSongs ? "songs" : "albums") }
    }
    override var tintSetting: String { "Look.ArtistTint" }
    override var findsIn: String? { "Artist" }

    init(_ name: String, service: OnlineArtist? = nil, picture: String? = nil) {
        self.name = name
        self.service = service
        self.picture = picture
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var artist: OnlineArtist { all?.artist ?? service ?? OnlineArtist(provider: .appleMusic, id: "", name: name) }

    override func loadView() {
        info = commandButton("Info", "info.circle") { [weak self] in
            guard let self, let life else { return }
            ReadingView.open(name, life, from: info)
        }
        info.isHidden = true
        station = commandButton("Station", "dot.radiowaves.left.and.right") { [weak self] in self?.playStation() }
        station.isHidden = !StreamingAccounts.signedIn.contains(.appleMusic)
        var add: NSButton!, share: NSButton!
        add = commandButton("Add To", "plus") { [weak self] in NSMenu(Actions.addToMenu(self?.playable ?? [], name: self?.name)).drop(from: add) }
        share = commandButton("Share", "square.and.arrow.up") { [name] in
            NSMenu(OnlineLinks.services.map { id, title in ActionItem(title) { OnlineLinks.share(service: id, kind: "artists", title: name, artist: name, path: nil) }.logo(id) }).drop(from: share)
        }
        share.isHidden = !Streaming.isOn
        let more = moreButton { [weak self] in
            guard let self else { return nil }
            if let person = owned.person { return Actions.menu([person], play: { [weak self] in self?.play() }, in: .page) }
            let artist = artist
            return Online.menu(OnlineItem(id: artist.id, title: artist.name, subtitle: "", artworkUrl: nil, externalUrl: nil, previewUrl: nil, duration: 0, trackCount: 0, year: 0,
                                          kind: .artist, provider: artist.provider, album: ""), onPage: true)
        }
        hero = HeroView(round: true, symbol: "music.microphone", buttons: [
            commandButton("Play", "play.fill", primary: true) { [weak self] in self?.play() },
            commandButton("Shuffle", "shuffle") { [weak self] in self?.play(shuffled: true) }, station, add, share, info, more,
        ])
        header(nil)
        super.loadView()
        hero.set(title: name, link: nil, details: "")
        if let picture { show(picture: picture) }
        hero.show(logoOf: name)
        wheel.style = .spinning
        wheel.isDisplayedWhenStopped = false
        view.add(wheel)
        activate(wheel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor), wheel.topAnchor.constraint(equalTo: view.topAnchor, constant: hero.height + 60))
    }

    private func show(picture: String) {
        let isFile = picture.hasPrefix("/")
        hero.show(art: isFile ? nil : picture, picture: isFile ? picture : nil)
        if !isFile { follow(art: picture) } else { follow(picture: picture) }
    }

    // MARK: Playing

    /// The paths of what the page is about: the library's songs, or else the best known ones.
    private var playable: [String] {
        let own = owned.songs.compactMap(\.paths.first)
        return own.isEmpty ? (all?.topSongs ?? []).compactMap(Self.path) : own
    }

    /// Where a song of a service is in the queue.
    static func path(_ item: OnlineItem) -> String? {
        guard item.kind == .track, !item.id.isEmpty else { return nil }
        return item.provider == .spotify ? "spotify:track:" + item.id : "applemusic://song/" + item.id
    }

    private func play(shuffled: Bool = false) {
        let own = owned.songs.compactMap(\.paths.first)
        if !own.isEmpty { return Player.shared.play(own, shuffled: shuffled) }
        guard let songs = all?.topSongs, !songs.isEmpty else {
            return Notices.show("Nothing to play", "There are no songs of \(name) here. Sign in to a streaming service to play them.", symbol: "music.note")
        }
        Player.shared.online.play(songs.map(\.track), shuffled: shuffled)
    }

    /// Goes on through the list, with what the library has and what the service has.
    override func play(from index: Int) {
        guard tracks.count == songs.count, tracks.contains(where: { $0.libraryPath == nil }) else { return super.play(from: index) }
        Player.shared.online.play(tracks, at: index)
    }

    private func playStation() {
        let artist = artist
        Task {
            guard let found = await Streaming.shared.ask(String.self, "artistStation", ["name": artist.name, "id": OnlineArtistPage.id(artist)]) else {
                station.isHidden = true
                return Notices.show("No station", "Apple Music has no station of \(artist.name).", symbol: "dot.radiowaves.left.and.right")
            }
            if let problem = Player.shared.online.open(address: found) { Notices.show("Can’t play this", problem, symbol: "link") }
        }
    }

    // MARK: Reading

    override func reload() {
        turn += 1
        let turn = turn, name = name
        Task {
            let found = await Library.shared.ask { catalog -> Owned in
                let person = catalog.person(name), known = person?.title ?? name
                return Owned(person: person, albums: catalog.entries(.albums, sort: Sort(by: "year", descending: true), artist: known),
                             songs: catalog.entries(.songs, sort: Sort(by: "album"), artist: known), related: [])
            }
            guard turn == self.turn else { return }
            let before = owned.related
            owned = found ?? Owned()
            owned.related = before
            if let art = owned.person?.art ?? owned.songs.first?.art, picture == nil {
                hero.show(art: art, picture: OnlineInfo.shared.keptPicture(of: name))
                follow(art: art)
            }
            display()
            if !isAsked {
                isAsked = true
                async let words: Void = readWords()
                async let service: Void = readService()
                _ = await (words, service)
            }
            await readRelated()
        }
    }

    private func readWords() async {
        if let file = await OnlineInfo.shared.picture(of: name) ?? OnlineInfo.shared.keptPicture(of: name) { show(picture: file) }
        if let text = await OnlineInfo.shared.biography(of: name), !text.isEmpty {
            life = text
            info.isHidden = false
            tell()
        }
        guard let top = await LivingCovers.artist(name, id: service.map(OnlineArtistPage.id) ?? NSNull(), pixels: 1080) else { return }
        if let colour = top.colour { follow(colour: colour) }
        if Settings.shared.bool("Look.ArtistTint") { hero.show(header: top.url) }
    }

    private func readService() async {
        guard Streaming.isOn, Streaming.isOnline || service != nil else { return display() }
        isReading = true
        if owned.songs.isEmpty { wheel.startAnimation(nil) }
        let known: Any = service.flatMap { $0.id.isEmpty ? nil : OnlinePlayback.json($0) } ?? NSNull()
        if let start = await Streaming.shared.ask(Start.self, "artist", ["name": name, "known": known]) {
            show(start.start)
            if start.hasMore, let whole = await Streaming.shared.ask(Catalogue.self, "artistWhole", ["key": start.key]) { show(whole) }
        } else {
            // Without a sign-in there still is what anybody can see.
            let albums = await Streaming.shared.ask([OnlineAlbum].self, "publicArtistAlbums", ["name": name]) ?? []
            if !albums.isEmpty {
                show(Catalogue(artist: artist, latestRelease: nil, topSongs: [], albums: albums.filter { !$0.isSingle }.map { OnlineItem($0) }, singles: albums.filter(\.isSingle).map { OnlineItem($0) },
                               liveAlbums: [], compilations: [], appearsOn: [], playlists: [], musicVideos: []))
            }
        }
        isReading = false
        wheel.stopAnimation(nil)
        display()
        concerts = await Concerts.of(artist)
        if !concerts.isEmpty { display() }
    }

    func show(_ found: Catalogue) {
        all = found
        listed = nil
        wheel.stopAnimation(nil)
        display()
    }

    private func readRelated() async {
        let turn = turn, name = name, similar = await OnlineInfo.shared.similar(to: name)
        let found = await Library.shared.ask { catalog -> [Person] in
            let names = catalog.related(to: name, genre: catalog.person(name)?.genre, similar: similar).prefix(32).map(\.name)
            var known: [String: Entry] = [:]
            if !names.isEmpty { for entry in catalog.people(names) { known[entry.title.lowercased()] = entry } }
            return names.map { ($0, known[$0.lowercased()]) }
        } ?? []
        guard turn == self.turn, found.map(\.name) != owned.related.map(\.name) || found.map(\.entry) != owned.related.map(\.entry) else { return }
        owned.related = found
        display()
    }

    private func readSongs() {
        guard listed == nil, !isReadingSongs, let all, !all.releases.isEmpty else { return }
        isReadingSongs = true
        let releases = all.releases
        Task {
            let found = await Streaming.shared.ask([AlbumSongs].self, "songsOf", ["releases": OnlinePlayback.json(releases)]) ?? []
            isReadingSongs = false
            // The rest of the releases may have come in between.
            guard releases == self.all?.releases else { return readSongs() }
            listed = found
            display()
        }
    }

    // MARK: Showing

    private func tell() {
        let songs = owned.songs
        var facts: [String]
        if songs.isEmpty {
            let count = all?.releases.count ?? 0
            facts = [count > 0 ? Format.count(count, "release") : "", count > 0 ? artist.provider.name : ""]
        } else {
            let genre = (try? Core.call("library.mainGenre", ["genres": songs.map(\.genre)])).flatMap(Core.object) as? String ?? ""
            facts = [Format.count(songs.count, "song"), Format.count(owned.albums.count, "album"), genre, Format.length(songs.reduce(0) { $0 + $1.durationMs })]
        }
        hero.set(title: name, link: nil, details: facts.filter { !$0.isEmpty }.joined(separator: " · "),
                 description: life.map { ReadingView.styled($0).string.replacingOccurrences(of: "\n", with: " ") })
    }

    private struct Placement: Decodable { struct Album: Decodable { var owned, release: Int? }; var albums: [Album]; var placed: [Int] }

    /// The library's albums where the service has them, each in the first list that has it.
    private func place(_ releases: [OnlineItem], _ placed: inout [Int], rest: Bool = false) -> [GridItem] {
        let own: [JSON] = owned.albums.map { ["title": $0.title, "year": $0.year, "songCount": $0.trackCount, "onDevice": $0.isLocal] }
        let asked: JSON = ["owned": own, "releases": releases.map { ["title": $0.title, "year": $0.year, "trackCount": $0.trackCount] as JSON }, "placed": placed, "withRest": rest]
        guard let found = try? Core.decode(Placement.self, Core.call("discography.place", asked)) else { return releases.map { card($0, in: releases) } }
        placed = found.placed
        return found.albums.compactMap { one in
            if let at = one.owned { return ownCard(owned.albums[at]) }
            return one.release.map { card(releases[$0], in: releases) }
        }
    }

    private func ownCard(_ album: Entry) -> GridItem { .album(album, subtitle: album.year > 0 ? String(album.year) : Format.count(album.trackCount, "track")) }

    private func card(_ item: OnlineItem, in list: [OnlineItem]) -> GridItem {
        var card = GridItem.online(item, in: list)
        if item.kind == .album, item.year > 0 { card.subtitle = String(item.year) }
        card.source = item.provider == .spotify ? 4 : 2
        return card
    }

    private func shelf(_ title: String, _ items: [GridItem], _ style: Shelf.Style = .card, beside: [NSView] = [], most: Int = 24) -> Shelf? {
        guard !items.isEmpty else { return nil }
        let key = "artist.\(name).\(title)"
        let made = Shelf(title, Array(items.prefix(most)), style, of: items, beside: beside, more: items.count <= most ? nil : {
            RootViewController.current?.go(.custom(OnlineMorePage.page(title, cards: items, key: key)))
        })
        // It is where the last one of its kind had been scrolled to.
        if let old = shelves.first(where: { $0.title == title }) { made.along = old.along }
        return made
    }

    private func `switch`(_ names: [String], _ chosen: Int, _ change: @escaping (Int) -> Void) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: names, trackingMode: .selectOne, target: nil, action: nil)
        control.selectedSegment = chosen
        control.act { [unowned control] in change(control.selectedSegment) }
        return control
    }

    private let flights = CoverFlights()

    /// The covers of the discography, by the album: those of its cards, or of the first song of each.
    private var covers: [(key: String, cover: CoverView, item: NSView)] {
        let cards = shelves.first { $0.title == "Discography" }?.cards.map { ($0.name, $0.cover, $0 as NSView) } ?? []
        return (cards + shownRows.map { ($0.song.album, $0.row.cover, $0.row) }).map { ($0.0.lowercased(), $0.1, $0.2) }
    }

    /// The albums and their songs have the same covers, which fly from one to the other.
    private func fly(_ change: () -> Void) {
        guard Motion.isOn, view.window != nil else { return change() }
        var known: Set<String> = []
        let old = covers.filter { view.bounds.intersects($0.cover.convert($0.cover.bounds, to: view)) && known.insert($0.key).inserted }.compactMap { flights.seen($0.cover, $0.key) }
        change()
        view.layoutSubtreeIfNeeded()
        let new = covers
        flights.fly(old, to: new.map { ($0.key, $0.cover) }, over: scroll, in: view, offset: scroll.contentView.bounds.minY)
        var left = Set(old.map(\.key))
        for (place, one) in new.enumerated() {
            let flies = left.remove(one.key) != nil && !one.cover.isHidden
            (one.item as? Card)?.comeIn(after: Flight.delay(place), withCover: !flies)
            (one.item as? SongRow)?.comeIn(after: Flight.delay(place), withCover: !flies)
        }
    }

    override func didScroll() {
        super.didScroll()
        flights.scrolled(scroll.contentView.bounds.minY)
    }

    func display() {
        tell()
        let none = Catalogue(artist: artist, latestRelease: nil, topSongs: [], albums: [], singles: [], liveAlbums: [], compilations: [], appearsOn: [], playlists: [], musicVideos: [])
        let all = all ?? none
        func cards(_ items: [OnlineItem]) -> [GridItem] { items.map { card($0, in: items) } }
        var placed: [Int] = []
        let singles = place(all.singles, &placed), live = place(all.liveAlbums, &placed), compilations = place(all.compilations, &placed)
        let albums = place(all.albums, &placed, rest: true)

        var above: [NSView] = []
        let latest = shelf("Latest release", all.latestRelease.map { cards([$0]) } ?? [])
        let top = shelf("Top songs", all.topSongs.map { song in
            var item = card(song, in: all.topSongs)
            item.subtitle = song.album.isEmpty ? song.subtitle : song.album
            return item
        }, .songs)
        if let latest, let top { above.append(Highlights(latest, top)) } else { above += [latest, top].compactMap { $0 } }
        if let next = shelf("Concerts", concerts.map { ConcertPage.card($0, artist: name) }, .songs, most: 6) { above.append(next) }

        // The songs of the library are all there is to list without any album.
        let hasSongs = !owned.songs.isEmpty || !all.releases.isEmpty
        let isList = hasSongs && (Self.showsSongs || albums.isEmpty)
        let kind = `switch`(["Albums", "Songs"], isList ? 1 : 0) { [weak self] chosen in
            Self.showsSongs = chosen == 1
            self?.fly { self?.display() }
        }
        kind.isEnabled = !albums.isEmpty
        kind.setAccessibilityLabel("Discography")
        var beside: [NSView] = [kind]
        if isList, isReadingSongs || listed == nil && !all.releases.isEmpty {
            let small = NSProgressIndicator()
            small.style = .spinning
            small.controlSize = .small
            small.startAnimation(nil)
            beside.append(small)
        }
        if isList { above.append(Shelf("Discography", [], beside: beside)) } else if let shelf = shelf("Discography", albums, beside: beside) { above.append(shelf) }
        header(nil, shelves: above)

        var below = [shelf("Music videos", cards(all.musicVideos), .wide), shelf("Playlists", cards(all.playlists)), shelf("Singles and EPs", singles), shelf("Live albums", live),
                     shelf("Compilations", compilations), shelf("Appears on", all.appearsOn.map { card($0, in: all.appearsOn) }), relatedShelf()].compactMap { $0 }
        if below.isEmpty, above.isEmpty { below = [] }
        footer(below)
        shelves = below + above.flatMap { ($0 as? Shelf).map { [$0] } ?? $0.subviews.compactMap { $0 as? Shelf } }

        if isList {
            let (rows, groups) = songRows()
            show(rows, groups: groups, jumps: false, empty: nil)
            readSongs()
        } else {
            tracks = []
            let isNothing = above.isEmpty && below.isEmpty && !isReading && isAsked
            show([], empty: isNothing ? nothing() : nil)
        }
    }

    private func nothing() -> NSView {
        guard service != nil else { return noMusic() }
        let words = !Streaming.isOn ? "Streaming is turned off." : Streaming.isOnline ? "Nothing was found for \(name)." : OnlinePlayback.unreachable
        return EmptyView("wifi.slash", "Couldn’t load this page", words, button: commandButton("Try Again", "arrow.clockwise", primary: true) { [weak self] in
            self?.isAsked = false
            self?.reload()
        })
    }

    private func relatedShelf() -> Shelf? {
        let known = owned.related.filter { $0.entry != nil }, others = owned.related.filter { $0.entry == nil }
        let isOwn = others.isEmpty || isInLibrary && !known.isEmpty
        let items = isOwn ? known.compactMap(\.entry).map(GridItem.artist) : others.map { person in
            let artist = OnlineArtist(provider: self.artist.provider, id: "", name: person.name)
            return GridItem(title: person.name, subtitle: "", art: nil, picture: OnlineInfo.shared.keptPicture(of: person.name), symbol: "music.microphone",
                            open: { RootViewController.current?.go(.custom(OnlineArtistPage.page(artist))) })
        }
        guard !known.isEmpty, !others.isEmpty else { return shelf("Related artists", items, .round) }
        let whose = `switch`(["In Library", "Not in Library"], isOwn ? 0 : 1) { [weak self] chosen in
            self?.isInLibrary = chosen == 0
            self?.shelves = []
            self?.display()
        }
        return shelf("Related artists", items, .round, beside: [whose])
    }

    private struct Group: Decodable {
        struct Song: Decodable { var owned: Int?; var listed: [Int]?; var trackNumber: Int }
        var album: String
        var songs: [Song]
    }

    /// Every song by its album, the newest first. The library's own are among those of the service.
    private func songRows() -> ([Entry], [RowGroup]) {
        let own = owned.songs
        tracks = []
        guard let listed, !listed.isEmpty else { return (own, Self.byAlbum(own)) }
        let asked: JSON = [
            "owned": own.map { ["path": $0.paths.first ?? "", "title": $0.title, "album": $0.album, "year": $0.year] as JSON },
            "albums": listed.map { one in ["title": one.album.title, "year": one.album.year, "songs": one.songs.map { ["title": $0.title, "queuePath": Self.path($0) ?? NSNull()] as JSON }] as JSON },
        ]
        guard let found = try? Core.decode([Group].self, Core.call("discography.mergeSongs", asked)) else { return (own, Self.byAlbum(own)) }
        var rows: [Entry] = [], groups: [RowGroup] = []
        for group in found {
            let first = rows.count
            for song in group.songs {
                if let at = song.owned {
                    let entry = own[at]
                    rows.append(entry)
                    tracks.append(OnlineTrack(title: entry.title, artist: entry.artist, album: entry.album, artworkUrl: entry.artworkUrl, duration: entry.durationMs, libraryPath: entry.paths.first))
                } else if let place = song.listed, place.count == 2 {
                    let item = listed[place[0]].songs[place[1]], album = listed[place[0]].album
                    rows.append(Entry(title: item.title, album: group.album, artist: item.subtitle, genre: "", year: album.year, trackNumber: song.trackNumber, trackCount: 0, createdMs: 0, modifiedMs: 0,
                                      durationMs: item.duration, rating: nil, fileName: "", paths: [Self.path(item) ?? item.externalUrl ?? item.id], isVideo: false,
                                      artworkUrl: item.artworkUrl ?? album.artworkUrl, source: item.provider == .spotify ? 4 : 2, inLibrary: false))
                    tracks.append(item.track)
                }
            }
            if rows.count > first { groups.append(RowGroup(title: group.album.isEmpty ? "Other songs" : group.album, rows: Array(first..<rows.count))) }
        }
        return (rows, groups)
    }

    /// The songs come sorted by album, so those of one are together already.
    private static func byAlbum(_ songs: [Entry]) -> [RowGroup] {
        var groups: [RowGroup] = []
        for (row, song) in songs.enumerated() {
            let title = song.album.isEmpty ? "Other songs" : song.album
            if groups.last?.title == title { groups[groups.count - 1].rows.append(row) } else { groups.append(RowGroup(title: title, rows: [row])) }
        }
        return groups.count > 1 ? groups : []
    }
}

/// An artist of a service, who may be in the library too.
enum OnlineArtistPage {
    static func page(_ artist: OnlineArtist, picture: String? = nil) -> CustomPage {
        CustomPage(id: "online.artist.\(artist.provider.rawValue).\(artist.id).\(artist.name)", title: artist.name, symbol: "music.microphone") { ArtistPage(artist.name, service: artist, picture: picture) }
    }

    static func id(_ artist: OnlineArtist) -> Any { artist.id.isEmpty || artist.provider != .appleMusic ? NSNull() : artist.id }
}
