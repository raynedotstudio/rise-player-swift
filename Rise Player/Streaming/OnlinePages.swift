import AppKit

/// The top of a page of a service: a hero, tinted like those of the library.
class OnlineHeroPage: ShelvesPage {
    var hero: HeroView!
    var tintSetting: String { "Look.AlbumTint" }
    private var colour: NSColor?
    private var look: NSKeyValueObservation?
    override var topInset: CGFloat { 0 }

    override func loadView() {
        let holder = NSView()
        hero.isCompact = isBelow
        holder.add(hero)
        activate(hero.topAnchor.constraint(equalTo: holder.topAnchor), hero.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                 hero.trailingAnchor.constraint(equalTo: holder.trailingAnchor), hero.bottomAnchor.constraint(equalTo: holder.bottomAnchor))
        setHeader(holder, height: hero.height)
        super.loadView()
        if !isBelow { HeroTop.attach(hero, to: scroll, of: self) }
        // The page is made before it is in the window, whose light or dark can also change later.
        look = view.observe(\.effectiveAppearance) { [weak self] _, _ in MainActor.assumeIsolated { self?.paint() } }
        paint()
    }

    /// Shows a picture at an address, or one of the files the core keeps.
    func show(picture: String?) {
        guard let picture else { return }
        let isFile = picture.hasPrefix("/")
        hero.show(art: isFile ? nil : picture, picture: isFile ? picture : nil)
        Task {
            colour = isFile ? await Artwork.shared.accent(ofPicture: picture) : await Artwork.shared.accent(of: picture)
            paint()
        }
    }

    private func paint() {
        // The theme goes by the cover first, as the tint is made for one or the other.
        if Settings.shared.bool("Player.AdaptiveAppTheme"), let colour {
            let isLight = (try? Core.call("colour.isLight", ["colour": colour.rgb])).flatMap(Core.object) as? Bool ?? false
            suited = NSAppearance(named: isLight ? .aqua : .darkAqua)
        } else {
            suited = nil
        }
        let page = Theme.page(colour, dark: suited.map { $0.name == .darkAqua } ?? Theme.isDark(view), setting: tintSetting)
        glaze = page
        hero.fade(into: page)
    }

    override func looksChanged() {
        super.looksChanged()
        hero.refresh()
        paint()
    }

    /// What is told when nothing came.
    func nothing(_ words: String? = nil) -> NSView {
        unreachablePage(words) { [weak self] in
            self?.isRead = false
            self?.reload()
        }
    }

    /// Changes in the library do not change what a service says.
    var isRead = false
}

/// An album or playlist of a service, which looks like one of the library.
final class OnlineListPage: HeroPage {
    private let item: OnlineItem
    private var tracks: [OnlineTrack] = []
    /// What plays them, once that is known.
    private var playable: [String] = []
    private var isRead = false
    private var notes: String?
    private var info: NSButton!
    private let wheel = NSProgressIndicator()
    private var isAlbumPage: Bool { item.kind == .album }
    override var findsIn: String? { isAlbumPage ? "Album" : "Playlist" }
    override var tintSetting: String { isAlbumPage ? "Look.AlbumTint" : "Look.PlaylistTint" }

    static func page(_ item: OnlineItem) -> CustomPage {
        CustomPage(id: "online.\(item.kind.rawValue).\(item.externalUrl ?? item.id)", title: item.title, symbol: item.symbol) { OnlineListPage(item) }
    }

    init(_ item: OnlineItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
        isAlbum = item.kind == .album
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let item = item
        let add = PullButton("Add To", "plus") { [weak self] in Actions.addToMenu(self?.playable ?? [], name: item.title) }
        let share = PullButton("Share", "square.and.arrow.up") {
            OnlineLinks.items(title: item.title, artist: item.subtitle, kind: item.kind, path: item.externalUrl, service: item.provider).share
        }
        info = commandButton("Info", "info.circle") { [weak self] in
            guard let self, let notes else { return }
            ReadingView.open(item.title, notes, from: info)
        }
        info.isHidden = true
        let more = PullButton("More", "ellipsis") { Online.menu(item, onPage: true).taken }
        hero = HeroView(round: false, symbol: item.symbol, buttons: [
            commandButton("Play", "play.fill", primary: true) { [weak self] in self?.play() },
            commandButton("Shuffle", "shuffle") { [weak self] in self?.play(shuffled: true) }, add, share, info, more,
        ]) {
            guard item.kind == .album, !item.subtitle.isEmpty else { return }
            Self.openArtist(item.subtitle, item.provider)
        }
        header("Tracks")
        super.loadView()
        wheel.style = .spinning
        wheel.controlSize = .regular
        wheel.isDisplayedWhenStopped = false
        view.add(wheel)
        activate(wheel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor), wheel.topAnchor.constraint(equalTo: view.topAnchor, constant: hero.height + 60))
        hero.logos.show(bit)
        tell(description: nil)
        show(picture: item.artworkUrl)
    }

    /// The service in the core's bits.
    private var bit: Int { item.provider == .spotify ? 4 : 2 }

    private static func openArtist(_ name: String, _ service: Service) {
        RootViewController.current?.go(.custom(OnlineArtistPage.page(OnlineArtist(provider: service, id: "", name: name))))
    }

    /// A picture at an address, or one of the files the core keeps.
    private func show(picture: String?) {
        guard let picture else { return }
        if picture.hasPrefix("/") {
            hero.show(art: nil, picture: picture)
            follow(picture: picture)
        } else {
            hero.show(art: picture)
            follow(art: picture)
        }
    }

    // MARK: Playing

    private func play(at place: Int = 0, shuffled: Bool = false) {
        tracks.isEmpty ? Online.play(item, shuffled: shuffled) : Player.shared.online.play(tracks, at: place, shuffled: shuffled)
    }

    override func play(from index: Int) { play(at: index) }
    override func play(only chosen: [Int]) { Player.shared.online.play(chosen.map { tracks[$0] }) }

    override func menu(of chosen: [Int]) -> NSMenu? {
        guard chosen.count == 1 else { return super.menu(of: chosen) }
        let track = tracks[chosen[0]]
        return Online.menu(OnlineItem(id: track.appleMusicId ?? track.spotifyId ?? track.trackId ?? "", title: track.title, subtitle: track.artist, artworkUrl: track.artworkUrl,
                                      externalUrl: Self.link(track), previewUrl: track.previewUrl, duration: track.duration, trackCount: 0, year: 0,
                                      kind: track.isVideo ? .musicVideo : .track, provider: item.provider, album: track.album))
    }

    override func openArtist(of song: Entry) { Self.openArtist(song.artist, item.provider) }
    override func openAlbum(of song: Entry) { if let path = song.paths.first { Online.openAlbum(of: path) } }

    private static func link(_ track: OnlineTrack) -> String? { track.path.flatMap { (try? Core.call("media.publicLink", ["path": $0])).flatMap(Core.object) as? String } }

    /// A song of the service, as a row of the library has it.
    private func entry(_ track: OnlineTrack, _ place: Int) -> Entry {
        Entry(title: track.title, album: track.album, artist: track.artist, genre: "", year: isAlbumPage ? item.year : 0, trackNumber: place + 1, trackCount: 0, createdMs: 0, modifiedMs: 0,
              durationMs: track.duration, rating: nil, fileName: "", paths: [track.path].compactMap { $0 }, isVideo: track.isVideo, elsewhere: nil,
              artworkUrl: track.artworkUrl ?? item.artworkUrl, source: bit, inLibrary: nil, section: .songs)
    }

    // MARK: Reading it

    private func tell(description: String?, name: String? = nil, by curator: String? = nil) {
        let length = tracks.reduce(0) { $0 + $1.duration }
        let count = tracks.isEmpty ? item.trackCount : tracks.count
        let details = [item.year > 0 ? String(item.year) : "", count > 0 ? Format.count(count, "track") : "", length > 0 ? Format.length(length) : "", item.provider.name]
        hero.set(title: name ?? item.title, link: curator ?? item.subtitle, details: details.filter { !$0.isEmpty }.joined(separator: " · "), description: description)
    }

    private struct Found: Decodable { var tracks: [OnlineTrack]; var problem: String? }
    private struct Playlist: Decodable { var name: String; var curator: String; var description: String; var artworkUrl: String? }
    private struct More: Decodable { var library: [Entry]; var service: [OnlineAlbum] }
    private var credits: NSView?, films: [OnlineItem] = [], others = More(library: [], service: []), featured: [GridItem] = []
    private var isInLibrary = false

    /// Changes in the library do not change what a service says, so it is asked once.
    override func reload() {
        guard !isRead else { return }
        isRead = true
        wheel.startAnimation(nil)
        Task {
            defer { wheel.stopAnimation(nil) }
            guard Streaming.isOn, let link = item.externalUrl else { return show([], empty: unreachablePage("Streaming is turned off.") { [weak self] in self?.again() }) }
            let found = await Streaming.shared.ask(Found.self, "collection", ["url": link])
            guard let found, !found.tracks.isEmpty else { return show([], empty: nothing(found.map { OnlinePlayback.words(for: $0.problem, link: link) }, link)) }
            tracks = found.tracks
            if item.artworkUrl == nil, isAlbumPage { show(picture: tracks[0].artworkUrl) }
            tell(description: nil)
            let songs = tracks.enumerated().map { entry($1, $0) }
            show(songs, empty: nil)
            wheel.stopAnimation(nil)
            hero.show(grid: isAlbumPage ? [] : songs)
            Task { await readFeatured(songs) }
            Task { playable = await Player.shared.online.paths(of: tracks) }
            if isAlbumPage {
                addVideo()
                await addMore(link)
            } else {
                await addDetails(link)
            }
        }
    }

    private func again() {
        isRead = false
        reload()
    }

    private func nothing(_ problem: String?, _ link: String) -> NSView {
        // Trying again would not help.
        if problem != nil, Streaming.isOnline, item.provider == .appleMusic, !StreamingAccounts.signedIn.contains(.appleMusic) {
            return EmptyView("person.crop.circle", "Sign In to See This", problem ?? "", button: commandButton("Sign In…", "person.crop.circle", primary: true) { StreamingAccounts.show() })
        }
        return unreachablePage(problem) { [weak self] in self?.again() }
    }

    private func addVideo() {
        Task { if let video = await LivingCovers.album(item.title, artist: item.subtitle, url: item.externalUrl, pixels: 480) {
            hero.show(video: video)
            if Settings.shared.bool("Look.AlbumTint") { hero.show(header: video) }
        } }
    }

    private func addDetails(_ link: String) async {
        guard let details = await Streaming.shared.ask(Playlist.self, "playlistDetails", ["url": link]) else { return }
        tell(description: details.description, name: details.name.isEmpty ? nil : details.name, by: details.curator.isEmpty ? nil : details.curator)
        if item.artworkUrl == nil { show(picture: details.artworkUrl) }
    }

    private func addMore(_ link: String) async {
        async let told = ServiceInfo.album(item.title, artist: item.subtitle, url: link)
        let catalog = Library.shared.current()
        let others = await Streaming.shared.ask(More.self, "moreAlbums", ["title": item.title, "artist": item.subtitle, "url": link], with: .some(catalog)) ?? More(library: [], service: [])
        let page = await told
        if let text = page?.notes, let plain = ServiceInfo.plain(text) {
            notes = text
            info.isHidden = false
            tell(description: plain.replacingOccurrences(of: "\n", with: " "))
        }
        let paths = [link] + tracks.compactMap { $0.appleMusicId.map { "applemusic://song/" + $0 } }
        let films = await Streaming.shared.ask([OnlineItem].self, "albumVideos", ["title": item.title, "artist": item.subtitle, "paths": paths]) ?? []
        let lines = AlbumCredits(page?.credits?.lines ?? [], width: table.bounds.width)
        (credits, self.films, self.others) = (lines.isEmpty ? nil : lines, films, others)
        pile()
    }

    /// Who else is on it, in the library or not.
    private func readFeatured(_ songs: [Entry]) async {
        let item = item, isAlbum = isAlbumPage
        let found = await Library.shared.ask { catalog -> [(String, Entry?)] in
            let names = Array((isAlbum ? catalog.guests(on: songs, by: item.subtitle) : catalog.artists(in: songs)).prefix(24))
            let known = Dictionary(catalog.people(names).map { ($0.title.lowercased(), $0) }) { first, _ in first }
            return names.map { ($0, known[$0.lowercased()]) }
        } ?? []
        guard !found.isEmpty else { return }
        featured = found.map { name, entry in
            entry.map(GridItem.artist) ?? .online(OnlineItem(id: "", title: name, subtitle: "", artworkUrl: nil, externalUrl: nil, previewUrl: nil, duration: 0, trackCount: 0, year: 0,
                                                             kind: .artist, provider: item.provider, album: ""))
        }
        pile()
    }

    /// Everything under the songs.
    private func pile() {
        var beside: [NSView] = []
        let isOwn = others.service.isEmpty || isInLibrary && !others.library.isEmpty
        if !others.service.isEmpty, !others.library.isEmpty {
            let whose = NSSegmentedControl(labels: ["In Library", "Not in Library"], trackingMode: .selectOne, target: nil, action: nil)
            whose.selectedSegment = isOwn ? 0 : 1
            whose.act { [weak self, unowned whose] in
                self?.isInLibrary = whose.selectedSegment == 0
                self?.pile()
            }
            beside = [whose]
        }
        let albums: [GridItem] = isOwn ? others.library.map { .album($0, subtitle: $0.year > 0 ? String($0.year) : $0.artist) } : others.service.map { album in
            var card = GridItem.online(OnlineItem(album))
            if album.year > 0 { card.subtitle = String(album.year) }
            return card
        }
        footer([credits, films.isEmpty ? nil : Shelf("Music Videos", films.map { .online($0, in: films) }, .wide),
                featured.isEmpty ? nil : Shelf("Featured Artists", featured, .round),
                albums.isEmpty ? nil : Shelf("More Albums by This Artist", albums, beside: beside)].compactMap { $0 })
        show(songs, empty: nil)
    }
}

/// What is told when nothing came.
@MainActor
func unreachablePage(_ words: String?, again: @escaping () -> Void) -> NSView {
    EmptyView("wifi.slash", "Couldn’t Load This Page", Streaming.isOnline ? words ?? OnlinePlayback.unreachable : OnlinePlayback.unreachable,
              button: commandButton("Try Again", "arrow.clockwise", primary: true, action: again))
}

/// All items of a shelf that was cut short.
final class OnlineMorePage: ShelvesPage {
    private let cards: [GridItem]
    private let name: String
    override var findsIn: String? { "List" }

    static func page(_ title: String, cards: [GridItem], key: String) -> CustomPage {
        CustomPage(id: "online.more." + key, title: title, symbol: "square.grid.2x2") { OnlineMorePage(title, cards) }
    }

    init(_ name: String, _ cards: [GridItem]) {
        self.name = name
        self.cards = cards
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        setHeader(PageHeader(name))
        super.loadView()
    }

    override func reload() {
        guard shelves.isEmpty else { return }
        show([OnlineShelf(nil, cards.allSatisfy { ["music.note", "ticket"].contains($0.symbol) } ? .list : .grid, cards)], empty: nil)
    }
}
