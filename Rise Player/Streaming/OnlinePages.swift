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
        if !isBelow { StickyBar.attach(hero, to: scroll, in: view) }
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
        EmptyView("wifi.slash", "Couldn’t load this page", Streaming.isOnline ? words ?? OnlinePlayback.unreachable : OnlinePlayback.unreachable, button: commandButton("Try Again", "arrow.clockwise", primary: true) { [weak self] in
            self?.isRead = false
            self?.reload()
        })
    }

    /// Changes in the library do not change what a service says.
    var isRead = false
}

/// An album or playlist of a service.
final class OnlineListPage: OnlineHeroPage {
    private let item: OnlineItem
    private var tracks: [OnlineTrack] = []
    override var findsIn: String? { item.kind == .album ? "Album" : "Playlist" }
    override var tintSetting: String { item.kind == .album ? "Look.AlbumTint" : "Look.PlaylistTint" }

    static func page(_ item: OnlineItem) -> CustomPage {
        CustomPage(id: "online.\(item.kind.rawValue).\(item.externalUrl ?? item.id)", title: item.title, symbol: item.symbol) { OnlineListPage(item) }
    }

    init(_ item: OnlineItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let item = item
        var more: NSButton!, add: NSButton!
        more = commandButton("More", "ellipsis") { Online.menu(item, onPage: true).drop(from: more) }
        add = commandButton("Add To", "plus") { [weak self] in
            Task {
                guard let tracks = self?.tracks, !tracks.isEmpty else { return }
                NSMenu(Actions.addToMenu(await Player.shared.online.paths(of: tracks), name: item.title)).drop(from: add)
            }
        }
        hero = HeroView(round: false, symbol: item.symbol, buttons: [
            commandButton("Play", "play.fill", primary: true) { [weak self] in self?.play() },
            commandButton("Shuffle", "shuffle") { [weak self] in self?.play(shuffled: true) }, add, more,
        ]) {
            guard item.kind == .album, !item.subtitle.isEmpty else { return }
            RootViewController.current?.go(.custom(OnlineArtistPage.page(OnlineArtist(provider: item.provider, id: "", name: item.subtitle))))
        }
        super.loadView()
        hero.logos.show(item.provider == .spotify ? 4 : 2)
        tell(description: nil)
        show(picture: item.artworkUrl)
    }

    private func play(at place: Int = 0, shuffled: Bool = false) {
        tracks.isEmpty ? Online.play(item, shuffled: shuffled) : Player.shared.online.play(tracks, at: place, shuffled: shuffled)
    }

    private func tell(description: String?, name: String? = nil, by curator: String? = nil) {
        let length = tracks.reduce(0) { $0 + $1.duration }
        let count = tracks.isEmpty ? item.trackCount : tracks.count
        let details = [item.year > 0 ? String(item.year) : "", count > 0 ? Format.count(count, "track") : "", length > 0 ? Format.length(length) : "", item.provider.name]
        hero.set(title: name ?? item.title, link: curator ?? item.subtitle, details: details.filter { !$0.isEmpty }.joined(separator: " · "), description: description)
    }

    private struct Found: Decodable { var tracks: [OnlineTrack]; var problem: String? }
    private struct Playlist: Decodable { var name: String; var curator: String; var description: String; var artworkUrl: String? }
    private struct More: Decodable { var service: [OnlineAlbum] }

    override func reload() {
        guard !isRead else { return }
        isRead = true
        isWorking = true
        Task {
            defer { isWorking = false }
            guard Streaming.isOn, let link = item.externalUrl else { return show([], empty: nothing("Streaming is turned off.")) }
            let found = await Streaming.shared.ask(Found.self, "collection", ["url": link])
            guard let found, !found.tracks.isEmpty else {
                // Trying again would not help.
                if found != nil, Streaming.isOnline, item.provider == .appleMusic, !StreamingAccounts.signedIn.contains(.appleMusic) {
                    return show([], empty: EmptyView("person.crop.circle", "Sign in to see this", OnlinePlayback.words(for: found?.problem, link: link),
                                                     button: commandButton("Sign In…", "person.crop.circle", primary: true) { StreamingAccounts.show() }))
                }
                return show([], empty: nothing(found.map { OnlinePlayback.words(for: $0.problem, link: link) } ?? OnlinePlayback.unreachable))
            }
            tracks = found.tracks
            if item.artworkUrl == nil, item.kind == .album { show(picture: tracks[0].artworkUrl) }
            tell(description: nil)
            if item.kind == .album { addVideo(tracks) }
            let songs = OnlineShelf(nil, .list, tracks.enumerated().map { place, track in card(track, place) })
            show([songs], empty: nil)
            isWorking = false
            if item.kind == .album { await addMore(songs, link) } else { await addDetails(link) }
        }
    }

    private func card(_ track: OnlineTrack, _ place: Int) -> GridItem {
        let play = { [weak self] in self?.play(at: place) ?? () }
        let artist = item.kind == .album && track.artist == item.subtitle ? "" : track.artist
        let length = track.duration > 0 ? Format.time(track.duration) : ""
        let service = item.provider
        let single = OnlineItem(id: track.appleMusicId ?? track.spotifyId ?? track.trackId ?? "", title: track.title, subtitle: track.artist, artworkUrl: track.artworkUrl,
                                externalUrl: Self.link(track), previewUrl: track.previewUrl, duration: track.duration, trackCount: 0, year: 0,
                                kind: track.isVideo ? .musicVideo : .track, provider: service, album: track.album)
        var card = GridItem(title: track.title, subtitle: artist + "\t" + length, art: item.kind == .album ? nil : track.artworkUrl ?? item.artworkUrl, symbol: "", open: play, play: play,
                            menu: { Online.menu(single) })
        card.words = track.artist + "\n" + track.album
        return card
    }

    private static func link(_ track: OnlineTrack) -> String? {
        let path = track.spotifyId.map { "spotify:track:" + $0 } ?? track.appleMusicId.map { "applemusic://song/" + $0 }
        return path.flatMap { (try? Core.call("media.publicLink", ["path": $0])).flatMap(Core.object) as? String }
    }

    private func addVideo(_ tracks: [OnlineTrack]) {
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

    private func addMore(_ songs: OnlineShelf, _ link: String) async {
        async let notes = ServiceInfo.notes(album: item.title, artist: item.subtitle, url: link)
        let catalog = Library.shared.current()
        let others = await Streaming.shared.ask(More.self, "moreAlbums", ["title": item.title, "artist": item.subtitle, "url": link], with: .some(catalog))?.service ?? []
        if let notes = await notes.flatMap(ServiceInfo.plain) { tell(description: notes) }
        let paths = [link] + tracks.compactMap { $0.appleMusicId.map { "applemusic://song/" + $0 } }
        let films = await Streaming.shared.ask([OnlineItem].self, "albumVideos", ["title": item.title, "artist": item.subtitle, "paths": paths]) ?? []
        guard !others.isEmpty || !films.isEmpty else { return }
        show([songs, OnlineShelf("Music videos", .wide, films.map { .online($0, in: films) }), OnlineShelf("More albums by this artist", .cards(160), others.map { .online(OnlineItem($0)) })], empty: nil)
    }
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
        setHeader(PageHeader(name, buttons: []))
        super.loadView()
    }

    override func reload() {
        guard shelves.isEmpty else { return }
        show([OnlineShelf(nil, cards.allSatisfy { ["music.note", "ticket"].contains($0.symbol) } ? .list : .grid, cards)], empty: nil)
    }
}
