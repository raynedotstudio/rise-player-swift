import AppKit

/// The streaming services and everything else that comes from the internet.
@MainActor
enum StreamingPart {
    private static let infoSource = ServiceInfoSource()
    private static var liking: Task<Void, Never>?

    static func start() {
        YtDlp.lookInUsualPlaces()
        Places.explore = ExplorePage.page
        OnlineInfo.shared.source = infoSource
        // What a CD is called, from MusicBrainz.
        Discs.lookUp = { id, tracks in
            guard let data = try? await Streaming.shared.ask("discRelease", ["discId": id, "trackCount": tracks]), let release = Core.object(data) as? JSON else { return nil }
            var cover: Data?
            if release["hasFrontArt"] as? Bool == true, let found = release["releaseId"] as? String { cover = await Streaming.shared.file("discCover", ["releaseId": found]) }
            return (release, cover)
        }
        LoopingCover.find = { now in await LivingCovers.album(now.album, artist: now.artist, pixels: 1080) }
        OnlineSearch.find = { await ServiceSearch.shared.find($0, filter: $1) }
        OnlineSearch.start = { await ServiceSearch.start() }
        addCommands()
        listen()
        RecentNames.repair()
        // Without an account nothing of this is needed, and no client is made.
        guard Streaming.isOn, Streaming.hasKeptSessions else { return }
        open()
    }

    /// Reads the accounts and their songs, aside: the keychain and the kept library take a moment.
    private static func open() {
        Task {
            let found = await Task.detached { Streaming.shared.services }.value
            guard !found.isEmpty else { return }
            Streaming.shared.putFirst()
            Streaming.shared.fuse()
            Streaming.shared.later("player.warmUp", ["provider": found[0].rawValue])
            ExploreSource.shared.use(found)
            StreamingAccounts.read()
            followLiked()
        }
    }

    private static func addCommands() {
        Commands.add("streaming.accounts", "Streaming Accounts…", "person.crop.circle") { StreamingAccounts.show() }
        Commands.add("smartQueue", "Smart Queue", "sparkles", on: { SmartQueue.isOn }) { SmartQueue.toggle() }
        Commands.add("streaming.devices", "Play Spotify On…", "hifispeaker", available: { Player.shared.online.service == .spotify }) {
            guard let view = RootViewController.current?.view, let window = view.window else { return }
            let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            NSMenu(devices()).popUp(positioning: nil, at: point, in: view)
        }
        Commands.add("streaming.explore", "Explore", "safari") { RootViewController.current?.go(.custom(ExplorePage.page)) }
        Menus.add(to: .go) { [ToolsPart.item("streaming.explore", "7")] }
        Menus.add(to: .playback) { Player.shared.online.service == .spotify ? [submenu("Play Spotify On", "hifispeaker", devices())] : [] }
        Menus.addForEntries(.share) { OnlineLinks.items(for: $0).share }
        Menus.addForEntries(.more) { OnlineLinks.items(for: $0).open }
    }

    /// The devices of the listener that Spotify can play on.
    static func devices() -> [NSMenuItem] {
        let online = Player.shared.online
        let items = online.devices.map { device in ActionItem(device.name, on: device.isActive) { online.play(on: device) } }
        if items.count > 1 { return items }
        let hint = NSMenuItem(title: "Open Spotify on another device to see it here", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        return items + [hint]
    }

    private static func listen() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ act: @escaping (Notification) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { note in MainActor.assumeIsolated { act(note) } }
        }
        on(.sessionChanged) { _ in
            StreamingAccounts.forgetProfiles()
            StreamingAccounts.read()
            RecentNames.repair()
            Task { await ExploreSource.shared.read() }
            Streaming.shared.putFirst()
            Streaming.shared.fuse()
            followLiked()
        }
        on(.readingChanged) { _ in
            StreamingNotices.follow()
            // The liked songs are read with the library.
            if Streaming.shared.status?.isReading == false { followLiked() }
        }
        on(.settingChanged) { note in
            switch note.object as? String {
            case "Player.Stream.Enabled":
                Streaming.isOn && Streaming.hasKeptSessions ? open() : (Streaming.shared.isOpen ? Streaming.shared.fuse() : ())
                Task { await ExploreSource.shared.read() }
            case "Streaming.FirstService": Streaming.shared.putFirst()
            case "Streaming.Explore": ExploreSource.shared.followSetting()
            case "Library.Cache.AlbumArt": if Streaming.shared.isOpen { Streaming.shared.fuse() }
            default: break
            }
        }
    }

    /// The songs liked on the services are among the favourites. With streaming off they stay as they are.
    private static func followLiked() {
        guard Streaming.isOn, Streaming.isOnline, !StreamingAccounts.signedIn.isEmpty || Streaming.shared.isOpen else { return }
        liking?.cancel()
        liking = Task {
            // Several changes come at once.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let data = try? await Streaming.shared.ask("likedSongs"), !Task.isCancelled, let liked = Core.object(data) else { return }
            Playlists.follow(liked: liked)
        }
    }
}
