import AppKit

/// What the cards of a service's albums, songs and concerts do, and what their menus offer.
@MainActor
enum Online {
    static func open(_ item: OnlineItem, in list: [OnlineItem] = []) {
        let go = { (page: CustomPage) in RootViewController.current?.go(.custom(page)) ?? () }
        switch item.kind {
        case .album, .playlist: go(OnlineListPage.page(item))
        case .artist: go(OnlineArtistPage.page(OnlineArtist(provider: item.provider, id: item.id, name: item.title), picture: item.artworkUrl))
        case .concert: go(ConcertPage.page(item))
        default: play(item, in: list)
        }
    }

    /// Plays an item. A song of a list brings the rest of the list.
    static func play(_ item: OnlineItem, in list: [OnlineItem] = [], shuffled: Bool = false) {
        guard Streaming.isOn else { return Notices.show("Can’t play this", OnlinePlayback.words(refusal: "streamingIsOff"), symbol: "wifi.slash") }
        let plays = (try? Core.call("streaming.plays", ["item": OnlinePlayback.json(item)])).flatMap(Core.object)
        if plays as? String == "track" {
            let songs = list.contains(item) ? list.filter { $0.kind == .track || $0 == item } : [item]
            Player.shared.online.play(songs.map(\.track), at: songs.firstIndex(of: item) ?? 0)
        } else if let address = (plays as? JSON)?["address"] as? String {
            if item.kind == .album || item.kind == .playlist { return Player.shared.online.open(collection: address, shuffled: shuffled) }
            if let problem = Player.shared.online.open(address: address) { Notices.show("Can’t play this", problem, symbol: "link") }
        } else {
            Notices.show("Can’t play this", "\(item.provider.name) has nothing to play for “\(item.title)”.", symbol: "music.note")
        }
    }

    /// The songs behind an item, as paths that play.
    static func paths(of item: OnlineItem) async -> [String] {
        await Player.shared.online.paths(of: tracks(of: item))
    }

    private static func tracks(of item: OnlineItem) async -> [OnlineTrack] {
        guard item.kind == .album || item.kind == .playlist, let link = item.externalUrl else { return [item.track] }
        struct Found: Decodable { var tracks: [OnlineTrack] }
        return await Streaming.shared.ask(Found.self, "collection", ["url": link])?.tracks ?? []
    }

    private static func withPaths(of item: OnlineItem, _ go: @escaping ([String]) -> Void) {
        Task {
            let paths = await paths(of: item)
            paths.isEmpty ? Notices.show("Couldn’t find anything to play", OnlinePlayback.nothingPlays, symbol: "music.note") : go(paths)
        }
    }

    /// `onPage` is for the page about it, which has buttons for some of this.
    static func menu(_ item: OnlineItem, in list: [OnlineItem] = [], onPage: Bool = false) -> NSMenu {
        // What may be offered, in the bits of the core's `RiseMediaAction`.
        let allowed = ((try? Core.call("streaming.menu", ["isRow": false, "kind": item.kind.rawValue, "provider": item.provider.rawValue]))
            .flatMap(Core.object) as? JSON)?["actions"] as? Int ?? 0
        let (play, queue, keep, details) = (1, 2, 4, 64)
        var items: [NSMenuItem] = []
        if allowed & play != 0, !onPage { items.append(ActionItem("Play", Icon.play) { self.play(item, in: list) }) }
        let isList = item.kind == .album || item.kind == .playlist
        if allowed & play != 0, !onPage, isList { items.append(ActionItem("Shuffle", Icon.shuffle) { self.play(item, shuffled: true) }) }
        if item.kind == .concert { items.append(ActionItem("Get Tickets", "ticket") { ConcertPage.getTickets(item) }) }
        if allowed & queue != 0 { items.append(ActionItem("Play Next", Icon.playNext) { withPaths(of: item) { Player.shared.enqueue($0, next: true) } }) }
        if !onPage {
            var places: [NSMenuItem] = allowed & queue == 0 ? [] : [ActionItem("Queue", Icon.playLast) { withPaths(of: item) { Player.shared.enqueue($0, next: false) } }, .separator()]
            if allowed & keep != 0 {
                places.append(ActionItem("New Playlist…", Icon.new) { withPaths(of: item) { Actions.newPlaylist($0) } })
                places += Playlists.all().map { playlist in ActionItem(playlist.name, Icon.playlist) { withPaths(of: item) { Actions.add($0, to: playlist) } } }
            }
            items.append(submenu("Add To", Icon.addTo, places))
        }
        if allowed & keep != 0, item.kind != .musicVideo { items += tasteItems(item, isList) }
        items.append(.separator())
        if allowed & details != 0, !item.subtitle.isEmpty, item.kind == .track || item.kind == .album {
            if item.kind == .track, let link = item.externalUrl { items.append(ActionItem("Go to Album", Icon.album) { openAlbum(of: link) }) }
            items.append(ActionItem("Go to Artist", Icon.artist) {
                RootViewController.current?.go(.custom(OnlineArtistPage.page(OnlineArtist(provider: item.provider, id: "", name: item.subtitle))))
            })
        }
        let links = OnlineLinks.items(title: item.title, artist: item.kind == .artist ? item.title : item.subtitle, kind: item.kind, path: item.externalUrl, service: item.provider)
        return .brief(items + [.separator(), submenu("Share", Icon.share, [ActionItem("Copy Info", Icon.copy) { Actions.copy([item.title, item.kind == .artist ? "" : item.subtitle].filter { !$0.isEmpty }.joined(separator: " – ")) }] + links.share)] + links.open)
    }

    /// The favourites, and whether it is to be suggested.
    private static func tasteItems(_ item: OnlineItem, _ isList: Bool) -> [NSMenuItem] {
        let add = ActionItem("Add to Favourites", Icon.favourite) { withPaths(of: item) { Actions.favourite($0, true) } }
        // What is on a list is only known once the service was asked.
        guard !isList else {
            return [add] + [("Suggest Less", "less", "will be suggested less"), ("Never Suggest", "never", "won’t be suggested")].map { title, value, words in
                ActionItem(title) {
                    Task {
                        let named = await tracks(of: item).compactMap { track in track.path.map { ["path": $0, "title": track.title, "artist": track.artist] } }
                        guard !named.isEmpty else { return Notices.show("Couldn’t read its songs", OnlinePlayback.unreachable, symbol: "music.note") }
                        _ = Settings.shared.call("suggestions.set", ["songs": named, "suggest": value])
                        Notices.show("“\(item.title)” \(words)", "", symbol: "sparkles")
                    }
                }
            }
        }
        guard let path = item.track.path else { return [add] }
        let isMarked = Playlists.favouritePaths().contains { $0.caseInsensitiveCompare(path) == .orderedSame }
        return [isMarked ? ActionItem("Remove from Favourites", Icon.unfavourite) { Actions.favourite([path], false) } : add]
            + Actions.suggestItems(named: [["path": path, "title": item.title, "artist": item.subtitle]], item.title)
    }

    /// Opens the page of the album a song is on.
    static func openAlbum(of path: String) {
        struct Origin: Decodable { var album: OnlineAlbum? }
        Task {
            guard let album = await Streaming.shared.ask(Origin.self, "origin", ["pathOrUrl": path])?.album else {
                return Notices.show("Couldn’t open the album", OnlinePlayback.unreachable, symbol: "square.stack")
            }
            RootViewController.current?.go(.custom(OnlineListPage.page(OnlineItem(album))))
        }
    }
}

extension OnlineTrack {
    /// What plays it.
    var path: String? { libraryPath ?? spotifyId.map { "spotify:track:" + $0 } ?? appleMusicId.map { "applemusic://song/" + $0 } }
}

extension OnlineItem {
    init(_ album: OnlineAlbum) {
        self.init(id: album.id, title: album.title, subtitle: album.artist, artworkUrl: album.artworkUrl, externalUrl: album.url, previewUrl: nil, duration: 0,
                  trackCount: album.trackCount, year: album.year, kind: .album, provider: Service(path: album.url) ?? .appleMusic, album: album.title)
    }

    var symbol: String {
        switch kind {
        case .album: "square.stack"
        case .playlist: "music.note.list"
        case .artist: "music.microphone"
        case .track: "music.note"
        case .station: "dot.radiowaves.left.and.right"
        case .musicVideo: "film"
        case .concert: "ticket"
        }
    }
}

@MainActor
extension GridItem {
    static func online(_ item: OnlineItem, in list: [OnlineItem] = []) -> GridItem {
        let plays = item.kind != .concert && item.kind != .artist
        return GridItem(title: item.title, subtitle: item.subtitle, art: item.artworkUrl, symbol: item.symbol, open: { Online.open(item, in: list) },
                        play: plays ? { Online.play(item, in: list) } : nil, menu: { Online.menu(item, in: list) })
    }
}

/// Links to share: an item's own page, or a search for it on the other services.
@MainActor
enum OnlineLinks {
    static let services = [("appleMusic", "Apple Music"), ("spotify", "Spotify"), ("youTubeMusic", "YouTube Music"), ("deezer", "Deezer")]

    /// The page of an album on the service the listener uses, for the songs that the library does not have.
    static func whole(_ album: OnlineAlbum) async -> OnlineItem? {
        guard Streaming.isOn, Streaming.isOnline else { return nil }
        var item = OnlineItem(album)
        guard StreamingAccounts.signedIn.contains(.spotify), !StreamingAccounts.signedIn.contains(.appleMusic) else { return item }
        let args: JSON = ["title": album.title, "artist": album.artist, "service": Service.spotify.rawValue, "kind": "albums", "path": NSNull()]
        guard let link = await Streaming.shared.ask(String.self, "shareLink", args), Service(path: link) == .spotify, link.contains("/album/") else { return item }
        (item.id, item.externalUrl, item.provider) = (link, link, .spotify)
        return item
    }

    /// What is for sending it to somebody, and where else it can be opened.
    static func items(title: String, artist: String, kind: OnlineItem.Kind, path: String?, service: Service?, albumSong: String? = nil) -> (share: [NSMenuItem], open: [NSMenuItem]) {
        var share: [NSMenuItem] = [], places: [NSMenuItem] = []
        let link = path.flatMap { (try? Core.call("media.publicLink", ["path": $0])).flatMap(Core.object) as? String ?? ($0.hasPrefix("https://") ? $0 : nil) }
        if let link, let service {
            places.append(ActionItem("Open in \(service.name)", Icon.openIn) { open(link, in: service) }.logo(service.rawValue))
        }
        if let link { share.append(ActionItem("Copy Link", Icon.link) { copy(link, "Link copied") }) }
        if let path, let link, Service(path: link) == .appleMusic, kind != .artist, kind != .concert {
            share.append(ActionItem("Copy Embed Code", Icon.embed) { copyEmbed(path) })
        } else if let albumSong {
            // Any of its songs tells the album.
            share.append(ActionItem("Copy Embed Code", Icon.embed) { copyEmbed(albumSong, ofAlbum: true) })
        }
        // A service has pages for these only.
        let libraryKind: String? = switch kind { case .track: "songs"; case .album: "albums"; case .artist: "artists"; case .musicVideo: "videos"; default: nil }
        if let libraryKind {
            share += [.separator()] + services.map { id, name in
                ActionItem("\(name) Link…") { self.share(service: id, kind: libraryKind, title: title, artist: artist, path: path) }.logo(id)
            }
        }
        if let path, (try? Core.call("itunes.songOf", ["path": path])).flatMap(Core.object) != nil {
            places.append(ActionItem("Show in iTunes Store", Icon.store) { openStore(path) })
        }
        return (share, places)
    }

    static func copy(_ text: String, _ words: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Notices.show(words, text, symbol: "doc.on.clipboard")
    }

    /// Opens a page in the service's own app when it is on this Mac, and in the browser otherwise.
    static func open(_ link: String, in service: Service) {
        guard let url = URL(string: link), ["https", "http"].contains(url.scheme) else { return }
        let id = service == .appleMusic ? "com.apple.Music" : "com.spotify.client"
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { NSWorkspace.shared.open(url); return }
        var address = url
        if service == .appleMusic {
            address = URL(string: "music" + link.dropFirst(url.scheme?.count ?? 0)) ?? url
        } else {
            let parts = url.path.split(separator: "/").suffix(2)
            if parts.count == 2 { address = URL(string: "spotify:" + parts.joined(separator: ":")) ?? url }
        }
        NSWorkspace.shared.open([address], withApplicationAt: app, configuration: .init()) { _, error in
            if error != nil { DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
        }
    }

    private static func copyEmbed(_ path: String, ofAlbum: Bool = false) {
        Task {
            guard let code = await Streaming.shared.ask(String.self, "embedCode", ["item": path, "ofAlbum": ofAlbum]) else {
                return Notices.show("No embed code", "Apple Music has none for this.", symbol: "chevron.left.forwardslash.chevron.right")
            }
            copy(code, "Embed code copied")
        }
    }

    static func share(service: String, kind: String, title: String, artist: String, path: String?) {
        Task {
            let args: JSON = ["title": title, "artist": artist, "service": service, "kind": kind, "path": path ?? NSNull()]
            guard let link = await Streaming.shared.ask(String.self, "shareLink", args), let url = URL(string: link) else {
                return Notices.show("Couldn’t make a link", OnlinePlayback.unreachable, symbol: "link")
            }
            guard let view = RootViewController.current?.view, let window = view.window else { return copy(link, "Link copied") }
            // Where the menu was, as that has gone by now.
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
        }
    }

    private static func openStore(_ path: String) {
        Task {
            guard let link = await Streaming.shared.ask(String.self, "storePage", ["path": path]), let url = URL(string: link) else {
                return Notices.show("Not in the store", "This song isn’t in the iTunes Store.", symbol: "bag")
            }
            NSWorkspace.shared.open(url)
        }
    }

    /// For songs, albums and artists of the library, wherever their menu is opened.
    static func items(for entries: [Entry]) -> (share: [NSMenuItem], open: [NSMenuItem]) {
        guard entries.count == 1, let entry = entries.first else { return ([], []) }
        if entry.isPerson { return items(title: entry.title, artist: entry.title, kind: .artist, path: nil, service: nil) }
        let all = entry.paths + (entry.elsewhere ?? [])
        let isAlbum = entry.trackNumber == 0 && entry.trackCount > 0
        let kind: OnlineItem.Kind = entry.isVideo ? .musicVideo : isAlbum ? .album : .track
        // A single song tells its own page. The songs of an album only tell theirs.
        let path = isAlbum ? nil : all.first { Service(path: $0) != nil }
        // Without a service or a name there is nothing to look for.
        guard path != nil || (Streaming.isOn && !entry.title.isEmpty && !entry.artist.isEmpty) else { return ([], []) }
        return items(title: entry.title, artist: entry.artist, kind: kind, path: path, service: path.flatMap(Service.init(path:)),
                     albumSong: isAlbum ? all.first { Service(path: $0) == .appleMusic } : nil)
    }
}
