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
        if item.kind == .album || item.kind == .playlist, let link = item.externalUrl {
            struct Found: Decodable { var tracks: [OnlineTrack] }
            let found = await Streaming.shared.ask(Found.self, "collection", ["url": link])
            return await Player.shared.online.paths(of: found?.tracks ?? [])
        }
        return await Player.shared.online.paths(of: [item.track])
    }

    private static func withPaths(of item: OnlineItem, _ go: @escaping ([String]) -> Void) {
        Task {
            let paths = await paths(of: item)
            paths.isEmpty ? Notices.show("Couldn’t find anything to play", OnlinePlayback.nothingPlays, symbol: "music.note") : go(paths)
        }
    }

    static func menu(_ item: OnlineItem, in list: [OnlineItem] = []) -> NSMenu {
        // What may be offered, in the bits of the core's `RiseMediaAction`.
        let allowed = ((try? Core.call("streaming.menu", ["isRow": false, "kind": item.kind.rawValue, "provider": item.provider.rawValue]))
            .flatMap(Core.object) as? JSON)?["actions"] as? Int ?? 0
        let (play, queue, keep, details) = (1, 2, 4, 64)
        let isPage = item.kind != .track && item.kind != .station && item.kind != .musicVideo
        var items: [NSMenuItem] = []
        if isPage { items.append(ActionItem("Open", "arrow.forward.circle") { open(item) }) }
        if allowed & play != 0 { items.append(ActionItem("Play", "play") { self.play(item, in: list) }) }
        if allowed & queue != 0 {
            items.append(ActionItem("Play Next", "text.line.first.and.arrowtriangle.forward") { withPaths(of: item) { Player.shared.enqueue($0, next: true) } })
            items.append(ActionItem("Add to Queue", "text.badge.plus") { withPaths(of: item) { Player.shared.enqueue($0, next: false) } })
        }
        if allowed & keep != 0 {
            let playlists = Playlists.all().map { playlist in ActionItem(playlist.name, "music.note.list") { withPaths(of: item) { Actions.add($0, to: playlist) } } }
            items.append(submenu("Add to Playlist", "music.note.list", [ActionItem("New Playlist…", "plus") { withPaths(of: item) { Actions.newPlaylist($0) } }]
                + (playlists.isEmpty ? [] : [.separator()] + playlists)))
        }
        if allowed & details != 0, !item.subtitle.isEmpty, item.kind == .track || item.kind == .album {
            items.append(.separator())
            if item.kind == .track, let link = item.externalUrl { items.append(ActionItem("Go to Album", "square.stack") { openAlbum(of: link) }) }
            items.append(ActionItem("Go to Artist", "music.microphone") {
                RootViewController.current?.go(.custom(OnlineArtistPage.page(OnlineArtist(provider: item.provider, id: "", name: item.subtitle))))
            })
        }
        items.append(.separator())
        items += OnlineLinks.items(title: item.title, artist: item.kind == .artist ? item.title : item.subtitle, kind: item.kind, path: item.externalUrl, service: item.provider)
        return NSMenu(items)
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

    static func items(title: String, artist: String, kind: OnlineItem.Kind, path: String?, service: Service?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let link = path.flatMap { (try? Core.call("media.publicLink", ["path": $0])).flatMap(Core.object) as? String ?? ($0.hasPrefix("https://") ? $0 : nil) }
        if let link, let service {
            items.append(ActionItem("Open in \(service.name)", "arrow.up.forward.app") { open(link, in: service) })
        }
        if let link { items.append(ActionItem("Copy Link", "link") { copy(link, "Link copied") }) }
        if let path, let link, Service(path: link) == .appleMusic, kind != .artist, kind != .concert {
            items.append(ActionItem("Copy Embed Code", "chevron.left.forwardslash.chevron.right") { copyEmbed(path) })
        }
        // A service has pages for these only.
        let libraryKind: String? = switch kind { case .track: "songs"; case .album: "albums"; case .artist: "artists"; case .musicVideo: "videos"; default: nil }
        if let libraryKind {
            items.append(submenu("Share Link", "square.and.arrow.up", services.map { id, name in
                ActionItem(name) { share(service: id, kind: libraryKind, title: title, artist: artist, path: path) }
            }))
        }
        if let path, (try? Core.call("itunes.songOf", ["path": path])).flatMap(Core.object) != nil {
            items.append(ActionItem("Show in iTunes Store", "bag") { openStore(path) })
        }
        return items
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

    private static func copyEmbed(_ path: String) {
        Task {
            guard let code = await Streaming.shared.ask(String.self, "embedCode", ["item": path, "ofAlbum": false]) else {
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
    static func items(for entries: [Entry]) -> [NSMenuItem] {
        guard entries.count == 1, let entry = entries.first else { return [] }
        let all = entry.paths + (entry.elsewhere ?? [])
        let isAlbum = entry.trackNumber == 0 && entry.trackCount > 0
        let kind: OnlineItem.Kind = entry.isVideo ? .musicVideo : isAlbum ? .album : .track
        // A single song tells its own page. The songs of an album only tell theirs.
        let path = isAlbum ? nil : all.first { Service(path: $0) != nil }
        // Without a service or a name there is nothing to look for.
        guard path != nil || (Streaming.isOn && !entry.title.isEmpty && !entry.artist.isEmpty) else { return [] }
        return items(title: entry.title, artist: entry.artist, kind: kind, path: path, service: path.flatMap(Service.init(path:)))
    }
}
