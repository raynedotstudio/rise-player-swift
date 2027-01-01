import AppKit

/// Plays what mpv does not play by itself: the songs of Apple Music, through MusicKit, and Spotify, in its own player,
/// and pages such as YouTube's, which have to be looked up first. `Player` asks it at each turn, and goes on
/// with mpv when it has nothing to say.
@MainActor
final class OnlinePlayback {
    /// The service whose player has the song, and nil while mpv does.
    private(set) var service: Service?
    private var attached: Set<Service> = []
    private var gathering: Task<Void, Never>?
    private unowned let player: Player
    private var streaming: Streaming { .shared }
    private let apple = AppleMusicPlayer()

    init(_ player: Player) {
        self.player = player
        apple.wentOn = { [weak self] path, song in
            self?.player.wentOn(to: path)
            self?.name(path, song)
        }
        apple.ended = { [weak player] in player?.ended() }
        apple.again = { [weak player] in player?.openAgain() }
        apple.broke = { [weak player] in player?.broke($0) }
        apple.stationSong = { [weak self] path, song in
            self?.streaming.call("noteStationSong", ["path": path, "song": Self.json(["title": song.title, "artist": song.artist, "album": song.album])])
            self?.player.retitle(path, title: song.title, artist: song.artist, album: song.album)
        }
        Streaming.shared.playerHappened = { [weak self] event in MainActor.assumeIsolated { self?.happened(event) } }
    }

    /// Another source has the song, as its own could not play it.
    struct Instead: Error { var path: String; var why: String }

    struct Refused: LocalizedError {
        var words: String
        var errorDescription: String? { words }
    }

    // MARK: Before anything is opened

    /// Links to albums and the like stand for songs, which are looked up first. Whether that is so, in which case
    /// `go` is given the songs later.
    /// `instead` of what plays, which also ends any other search for something to play.
    func lookUp(_ paths: [String], instead: Bool, _ go: @escaping ([String]) -> Void) -> Bool {
        let links = paths.filter(Self.isCollection)
        guard !links.isEmpty else { return false }
        guard Streaming.isOn else { tellOff(); return true }
        if instead { gathering?.cancel() }
        let search = Task {
            Notices.show("Looking up the songs…", links.count == 1 ? "This takes a moment." : "\(links.count) links", symbol: "magnifyingglass")
            guard let found = await streaming.ask(Expanded.self, "expand", ["paths": paths]), !Task.isCancelled else {
                if !Task.isCancelled { Notices.show("Couldn’t open the link", Self.unreachable, symbol: "wifi.slash") }
                return
            }
            if let left = found.leftOut { Notices.show("Couldn’t open everything", Self.words(for: left.problem, link: left.link), symbol: "link") }
            if !found.paths.isEmpty { go(found.paths) }
        }
        if instead { gathering = search }
        return true
    }

    /// The listener has put something else on.
    func forgetLinks() {
        gathering?.cancel()
        gathering = nil
    }

    private struct Expanded: Decodable {
        struct Left: Decodable { var link: String; var problem: String? }
        var paths: [String]
        var leftOut: Left?
    }

    static func isCollection(_ path: String) -> Bool {
        guard path.hasPrefix("http") || path.hasPrefix("spotify:"), let service = Service(path: path) else { return false }
        let source = Core.source(of: path)
        return service == .appleMusic ? !source.apple_music : !source.spotify
    }

    /// Opens an address that was typed or handed over. Gives why it cannot.
    func open(address: String) -> String? {
        let planned = (try? Core.call("playback.open", ["paths": [address], "isStreamingOn": Streaming.isOn, "wantsFolder": false])).flatMap(Core.object) as? JSON
        switch planned?["does"] as? String {
        case "play":
            player.play(planned?["paths"] as? [String] ?? [])
        case "lookUp":
            if let link = planned?["link"] as? String { open(collection: link) }
        default:
            return Self.words(refusal: planned?["why"] as? String)
        }
        return nil
    }

    private struct Collection: Decodable { var tracks: [OnlineTrack]; var problem: String? }

    /// Plays an album, playlist or the like from its address. The first song starts at once, and the rest follow.
    func open(collection link: String, shuffled: Bool = false) {
        guard Streaming.isOn else { return tellOff() }
        gathering?.cancel()
        gathering = Task {
            let found = await streaming.ask(Collection.self, "collection", ["url": link])
            guard !Task.isCancelled else { return }
            guard let found, !found.tracks.isEmpty else {
                Notices.show("Couldn’t open this", found.map { Self.words(for: $0.problem, link: link) } ?? Self.unreachable, symbol: "link")
                return
            }
            await gather(shuffled ? found.tracks.shuffled() : found.tracks, at: 0)
        }
    }

    /// Plays some songs of a service, from one of them on.
    func play(_ tracks: [OnlineTrack], at place: Int = 0, shuffled: Bool = false) {
        guard Streaming.isOn else { return tellOff() }
        guard !tracks.isEmpty else { return }
        gathering?.cancel()
        gathering = Task { await gather(shuffled ? tracks.shuffled() : tracks, at: shuffled ? 0 : place) }
    }

    private struct Placed: Decodable { var place: Int; var path: String }

    private func gather(_ tracks: [OnlineTrack], at asked: Int) async {
        guard let first = await streaming.ask(Placed.self, "firstPlayable", ["tracks": Self.json(tracks), "asked": asked]), !Task.isCancelled else {
            if !Task.isCancelled { Notices.show("Couldn’t find anything to play", Self.nothingPlays, symbol: "music.note") }
            return
        }
        guard player.start(gathering: first.path, at: first.place, of: tracks.count) else { return }
        while !Task.isCancelled {
            let places = player.queue.nextToGather()
            if places.isEmpty { return }
            let found = await streaming.ask([String?].self, "playables", ["tracks": Self.json(places.map { tracks[$0] })]) ?? []
            guard !Task.isCancelled else { return }
            for (at, place) in places.enumerated() {
                guard player.gathered(found.indices.contains(at) ? found[at] : nil, at: place) else { return }
            }
        }
    }

    /// The paths that play some songs, for adding them to the queue or a playlist.
    func paths(of tracks: [OnlineTrack]) async -> [String] {
        guard Streaming.isOn else { return [] }
        return (await streaming.ask([String?].self, "playables", ["tracks": Self.json(tracks)]) ?? []).compactMap { $0 }
    }

    static func json(_ value: some Encodable) -> Any {
        (try? JSONEncoder().encode(value)).flatMap(Core.object) ?? NSNull()
    }

    private func tellOff() { Notices.show("Can’t play this", Self.words(refusal: "streamingIsOff"), symbol: "wifi.slash") }

    // MARK: Opening

    /// What to call something online before it is open.
    struct Details: Decodable { var title: String; var artist: String; var album: String; var duration: Int64; var isVideo: Bool }

    func details(of path: String) -> Details? {
        guard path.contains(":"), !path.hasPrefix("/") else { return nil }
        return streaming.call(Details.self, "openingDetails", ["path": path])
    }

    private struct Loaded: Decodable {
        var title: String
        var artist: String
        var album: String
        var problem: String?
        var detail: String
        var playsElsewhere: Bool
    }

    /// Opens an item with whatever plays it.
    func load(_ path: String, at position: Int64, languages: (audio: String, subtitles: String), in engine: Engine) async throws -> Opened {
        let turn = engine.ask()
        let source = Core.source(of: path)
        let refusal = path.contains("://") || path.contains("spotify:")
            ? (try? Core.call("playback.obstacle", ["path": path, "isStreamingOn": Streaming.isOn, "hasYtDlp": YtDlp.isInstalled])).flatMap(Core.object) as? String : nil
        if let refusal { throw Refused(words: Self.words(refusal: refusal)) }
        guard source.apple_music || source.spotify else {
            leave()
            guard source.stream else { return try await engine.load(path, turn: turn, at: position, languages: languages) }
            guard Streaming.isOnline || Self.isOnThisNetwork(path) else { throw Refused(words: Self.unreachable) }
            // What played goes on until this is found, but not to what followed it.
            engine.call("setNext", ["next": NSNull()])
            let extra = try await prepare(path, isMusic: source.youtube_music)
            do {
                return try await engine.load(path, turn: turn, at: position, languages: languages, extra: extra)
            } catch let error as CoreError where !error.isCancelled {
                // mpv only says that loading failed.
                let host = URL(string: path)?.host ?? path
                throw Refused(words: Streaming.isOnline ? "“\(host)” has nothing here that plays. It may be gone, or only open to people who are signed in there." : Self.unreachable)
            }
        }
        let mine: Service = source.apple_music ? .appleMusic : .spotify
        if service != mine { leave() }
        engine.call("cancelLoad")
        engine.call("stop")
        service = mine
        if mine == .appleMusic { return try await openApple(path, at: position) }
        attach(mine)
        guard let loaded = await streaming.ask(Loaded.self, "player.open", ["path": path]) else { throw Refused(words: Self.unreachable) }
        try Task.checkCancellation()
        if let problem = loaded.problem {
            let why = Self.words(player: problem, loaded.detail, mine)
            if loaded.playsElsewhere, let copy = await streaming.ask(String.self, "fallback", ["path": path]) { throw Instead(path: copy, why: why) }
            throw Refused(words: why)
        }
        if position > 0 { seek(to: position) }
        return Opened(path: path, title: loaded.title, isVideo: false,
                      features: .init(audio: 1, video: 0, subtitles: 0, chapters: 0, seekable: true),
                      metadata: .init(title: loaded.title, mediaTitle: loaded.title, artist: loaded.artist, album: loaded.album))
    }

    /// MusicKit knows what a song is called when nobody else does yet.
    private func name(_ path: String, _ song: AppleMusicPlayer.Heard) {
        guard player.now?.path == path, player.now?.artist.isEmpty == true, !song.title.isEmpty else { return }
        player.retitle(path, title: song.title, artist: song.artist, album: song.album)
    }

    private func openApple(_ path: String, at position: Int64) async throws -> Opened {
        player.followMacVolume(true)
        do {
            let heard = try await apple.open(path, at: position, speed: player.speed)
            name(path, heard)
            return Opened(path: path, title: heard.title, isVideo: false,
                          features: .init(audio: 1, video: 0, subtitles: 0, chapters: 0, seekable: !apple.isStation),
                          metadata: .init(title: heard.title, mediaTitle: heard.title, artist: heard.artist, album: heard.album))
        } catch let failure as AppleMusicPlayer.Failure {
            if failure.playsElsewhere, let copy = await streaming.ask(String.self, "fallback", ["path": path]) { throw Instead(path: copy, why: failure.words) }
            throw Refused(words: Streaming.isOnline ? failure.words : Self.unreachable)
        }
    }

    /// A server at home answers without the internet.
    static func isOnThisNetwork(_ path: String) -> Bool {
        guard let host = URL(string: path)?.host else { return false }
        return host == "localhost" || host.hasSuffix(".local") || !host.contains(".") || ["10.", "127.", "192.168.", "169.254."].contains(where: host.hasPrefix)
            || (host.hasPrefix("172.") && (16...31).contains(Int(host.split(separator: ".").dropFirst().first ?? "") ?? 0))
    }

    private struct FoundStream: Decodable { var mediaUrl: String; var refererUrl: String? }

    /// What mpv needs to know to open a stream: where it really is, or its sound when that was looked up.
    private func prepare(_ path: String, isMusic: Bool) async throws -> JSON {
        var extra: JSON = ["quality": Self.limit]
        if isMusic {
            var found = streaming.call("readyStream", ["url": path])
            if found == nil, let data = try? await streaming.ask("directStream", ["url": path, "isUrgent": true]) { found = Core.object(data) }
            if let found { extra["direct"] = found }
            return extra
        }
        let data = try await streaming.ask("openStream", ["url": path])
        guard let found = Core.object(data) as? JSON, let opened = try? Core.decode(FoundStream.self, data) else { return extra }
        if let failure = found["failure"], !(failure is NSNull) { throw Refused(words: Self.words(stream: failure, path)) }
        extra["found"] = ["url": opened.mediaUrl, "referrer": opened.refererUrl ?? NSNull()] as JSON
        return extra
    }

    /// The most lines worth fetching for this screen, or what the listener chose.
    static var limit: JSON {
        let quality = Settings.shared.string("Player.Stream.Quality")
        let screen = Self.screen
        let lines = (try? Core.call("playback.lineLimit", ["quality": quality, "screenWidth": screen.width, "screenHeight": screen.height])).flatMap(Core.object)
        return ["lines": lines ?? NSNull(), "isOfScreen": Int(quality) == nil]
    }

    static var screen: (width: Int, height: Int) {
        guard let screen = NSScreen.main else { return (0, 0) }
        return (Int(screen.frame.width * screen.backingScaleFactor), Int(screen.frame.height * screen.backingScaleFactor))
    }

    /// Has a song looked up that nobody here knows the name of. Its service's player says it too, but only once it plays.
    func findName(_ path: String) {
        guard Streaming.isOn, Core.source(of: path).spotify else { return }
        Task {
            // Spotify does not answer every time.
            for pause in [0, 1, 3, 6] {
                try? await Task.sleep(for: .seconds(pause))
                guard player.now?.path == path, player.isUnnamed else { return }
                guard let song = await streaming.ask(SongNames.Details.self, "spotify.details", ["path": path]), !song.title.isEmpty else { continue }
                guard player.now?.path == path, player.isUnnamed else { return }
                if let picture = song.artworkUrl { OnlineArtwork.note(picture, for: path) }
                return player.retitle(path, title: song.title, artist: song.artist, album: song.album)
            }
        }
    }

    /// What a stream calls itself, once it plays.
    func name(_ path: String) {
        guard Core.source(of: path).stream else { return }
        struct Info: Decodable { var title: String; var artist: String; var album: String; var artworkUrl: String? }
        Task {
            guard let info = await streaming.ask(Info.self, "streamInfo", ["url": path]), !info.title.isEmpty else { return }
            if let picture = info.artworkUrl { OnlineArtwork.note(picture, for: path) }
            player.retitle(path, title: info.title, artist: info.artist, album: info.album)
        }
    }

    /// Has the next song looked up, so that it starts sooner. Whether mpv has no part in it.
    func getReady(_ next: String?) -> Bool {
        if service == .appleMusic { apple.prepare(next) }
        guard let next, next.contains(":"), !next.hasPrefix("/") else { return service != nil }
        let source = Core.source(of: next)
        if source.apple_music || source.spotify {
            if service == .spotify, source.spotify { streaming.later("player.prepare", ["path": next]) }
            return true
        }
        if source.stream, Streaming.isOn { Task { _ = try? await streaming.ask("prepareStream", ["url": next]) } }
        return service != nil || source.stream
    }

    // MARK: The service's player

    private func attach(_ service: Service) {
        if attached.insert(service).inserted { streaming.call("player.attach", ["provider": service.rawValue, "isAttached": true]) }
        setUp(speed: player.speed)
    }

    /// Lets go of the service's player, for mpv to play.
    func leave() {
        guard let service else { return }
        self.service = nil
        if service == .appleMusic {
            apple.stop()
            player.followMacVolume(false)
        } else {
            AirPlay.shared.drop()
            streaming.call("player.stop", ["provider": service.rawValue])
        }
    }

    /// The app ends. The services' players are programs of their own, which would go on without it, and keep the next one from starting.
    func close() {
        leave()
        if streaming.isOpen { streaming.call("player.closeAll") }
    }

    var state: RisePlayerState? {
        if service == .appleMusic {
            let now = apple.state
            return RisePlayerState(playing: now.playing, seekable: now.duration > 0, position_ms: now.position, duration_ms: now.duration)
        }
        guard let service, let handle = streaming.openHandle else { return nil }
        var web = RiseWebState()
        _ = rise_client_player_state(handle, service.number, &web)
        return RisePlayerState(playing: web.playing, seekable: web.has_media && web.duration_ms > 0, position_ms: max(0, web.position_ms - AirPlay.shared.behind), duration_ms: web.duration_ms)
    }

    private func tell(_ method: String, _ args: JSON = [:]) -> Bool {
        guard let service else { return false }
        streaming.call(method, args.merging(["provider": service.rawValue]) { a, _ in a })
        return true
    }

    func togglePause() -> Bool {
        if service == .appleMusic { apple.toggle(); return true }
        AirPlay.shared.drop()
        return tell("player.toggle")
    }

    @discardableResult func seek(to ms: Int64) -> Bool {
        if service == .appleMusic { apple.seek(to: ms); return true }
        AirPlay.shared.drop()
        return tell("player.seek", ["position": ms])
    }

    /// Volume, speed and the like, which each player is told by itself.
    func setUp(speed: Double? = nil) {
        guard let service else { return }
        guard service != .appleMusic else { return speed.map(apple.set(speed:)) ?? () }
        let settings: JSON = ["volume": min(player.helperVolume.level, 100), "isMuted": player.helperVolume.isMuted, "crossfadeSeconds": Engine.crossfade,
                              "smartVolume": Settings.shared.bool("Player.SmartVolume")]
        streaming.call("player.setUp", ["provider": service.rawValue, "settings": settings])
    }

    /// A station, or what another of Spotify's apps put on, goes on by itself.
    func skip() -> Bool {
        guard goesOn else { return false }
        if service == .appleMusic { apple.skip(); return true }
        AirPlay.shared.drop()
        return tell("player.skip")
    }

    var goesOn: Bool {
        guard let service else { return false }
        return service == .spotify ? streaming.call("spotify.followsOtherApp") as? Bool == true
            : player.now.map { $0.path.contains("station") } ?? false
    }

    private struct Song: Decodable { var path: String; var title: String; var artist: String; var album: String; var artworkUrl: String? }

    private func happened(_ event: JSON) {
        let kind = event["kind"] as? String ?? ""
        let from = (event["provider"] as? String).flatMap(Service.init(rawValue:))
        if kind == "devices" { return NotificationCenter.default.post(name: .spotifyDevicesChanged, object: nil) }
        if kind == "remote", let song = event["song"] { return sent(song, isElsewhere: event["isElsewhere"] as? Bool ?? false) }
        guard let service, from == service else { return }
        switch kind {
        case "completed": player.ended()
        case "changed": player.look()
        case "failed": player.broke("\(service.name) stopped playing. \(event["detail"] as? String ?? "")")
        case "previewOnly":
            player.broke("\(service.name) only offered a short preview. Check that your subscription is active, then sign in again in Settings.")
        case "nowPlaying":
            guard let data = try? JSONSerialization.data(withJSONObject: event["song"] ?? [:]), let song = try? Core.decode(Song.self, data) else { return }
            if song.path.contains("station") { streaming.call("noteStationSong", ["path": song.path, "song": Self.json(["title": song.title, "artist": song.artist, "album": song.album, "artworkUrl": song.artworkUrl])]) }
            player.retitle(song.path, title: song.title, artist: song.artist, album: song.album, picture: song.artworkUrl)
        case "queue": takeQueue()
        default: break
        }
    }

    // MARK: Spotify's other devices

    struct Device: Decodable { var id: String; var name: String; var kind: String; var isActive: Bool; var isHere: Bool; var volume: Int?
        var symbol: String {
            let kind = kind.lowercased()
            let symbols = [("phone", "iphone"), ("tablet", "ipad"), ("computer", "laptopcomputer"), ("tv", "tv"), ("console", "gamecontroller"), ("car", "car"), ("watch", "applewatch")]
            return symbols.first { kind.contains($0.0) }?.1 ?? "hifispeaker"
        }
    }

    var devices: [Device] { service == .spotify ? streaming.call([Device].self, "spotify.devices") ?? [] : [] }

    /// The other device of the listener that plays instead of this Mac.
    var playsOn: String? { devices.first { $0.isActive && !$0.isHere }?.name }

    func play(on device: Device) {
        Task {
            if await streaming.ask(Bool.self, "spotify.playOn", ["id": device.id]) != true {
                Notices.show("Couldn’t switch to \(device.name)", "Check that Spotify is open there.", symbol: "hifispeaker")
            }
        }
    }

    /// Another of Spotify's apps put a song on, which is shown and controlled here too.
    private func sent(_ song: Any, isElsewhere: Bool) {
        let path = (song as? JSON)?["path"] as? String ?? song as? String ?? ""
        guard !path.isEmpty, path != player.now?.path else { return }
        let after = player.queue.sent(path, isElsewhere: isElsewhere, isBusy: player.isBusy, hasMedia: player.now != nil)
        switch after?["do"] as? String {
        case "openCurrent": player.openAgain()
        case "openAlone":
            player.play([path])
            let turn = after?["turn"] ?? 0
            Task {
                let theirs = await streaming.ask([String].self, "spotify.queue", ["path": path])
                if player.queue.endFollowing(turn), let theirs { player.take(fromSpotify: theirs) }
            }
        default: break
        }
    }

    private func takeQueue() {
        guard let path = player.now?.path else { return }
        Task {
            guard let theirs = await streaming.ask([String].self, "spotify.queue", ["path": path]), player.now?.path == path else { return }
            player.take(fromSpotify: theirs)
        }
    }

    /// Tells Spotify what follows, for its other apps to show.
    func shareQueue() {
        guard service == .spotify else { return }
        let songs = player.queue.forSpotify()
        streaming.later("spotify.setQueue", ["songs": songs])
    }

    // MARK: Words

    static let unreachable = "Check your internet connection and try again."
    static var nothingPlays: String { Streaming.isOnline ? noSource : unreachable }
    private static let noSource = "None of these songs can be played here. Sign in to a streaming service to play them in full."

    static func words(refusal: String?) -> String {
        switch refusal {
        case "streamingIsOff": "Streaming is turned off. Turn it on in Settings to play from the internet."
        case "needsYtDlp": "YouTube videos need yt-dlp, which isn’t on this Mac. Install it with Homebrew (brew install yt-dlp), then try again."
        case "hasCredentials": "This address has a user name or password in it, which Rise Player doesn’t open."
        default: "This isn’t an address Rise Player can open."
        }
    }

    static func words(for problem: String?, link: String) -> String {
        guard Streaming.isOnline else { return unreachable }
        guard Service(path: link) == .appleMusic else {
            return problem == "notSupported" ? "This isn’t a Spotify track, album, artist or playlist link." : "Spotify returned no songs for this link."
        }
        switch problem {
        case "notSupported": return "This isn’t an Apple Music link Rise Player can open."
        case "signIn": return "Sign in to Apple Music in Settings to open playlists, mixes and library items."
        case "signInForStation": return "Sign in to Apple Music in Settings to play radio stations."
        case "signInForVideo": return "Sign in to Apple Music in Settings to play music videos."
        case "sessionExpired": return "Your Apple Music session has expired. Sign in again in Settings."
        case "stationUnavailable": return "Apple Music couldn’t open this station."
        case "videoNotFound": return "This music video couldn’t be found."
        // Apple tells everybody the songs that its store sells, and only subscribers those that it does not, as of DJ mixes.
        case _ where !StreamingAccounts.signedIn.contains(.appleMusic): return "Apple Music only shows these songs to people who are signed in."
        default: return "Apple Music returned no playable songs for this link."
        }
    }

    static func words(player problem: String, _ detail: String, _ service: Service) -> String {
        let name = service.name
        switch problem {
        case "notSupported": return "This is not a song \(name) can play."
        case "notStarted": return "\(name) did not start. Check your connection and try again."
        case "signIn": return "\(name) needs you to sign in again before it can play full songs."
        case "tooSlow": return "\(name) took too long to start this song. Check your connection and try again."
        case "stationFailed": return "\(name) could not play this station. \(detail)"
        case "songFailed": return "\(name) couldn’t play this song."
        case "unavailable": return detail
        default: return "The \(name) player could not be opened. \(detail)"
        }
    }

    static func words(stream failure: Any, _ path: String) -> String {
        if let refused = (failure as? JSON)?["refused"] { return "The server answered with error \(refused). The stream may be unavailable or expired." }
        return switch failure as? String {
        case "protected", "protectedSmoothStreaming": "This stream is protected, and only its own app or website can play it."
        default: "“\(URL(string: path)?.host ?? path)” can’t be reached. \(unreachable)"
        }
    }
}

extension Notification.Name {
    static let spotifyDevicesChanged = Notification.Name("RiseSpotifyDevicesChanged")
}

extension Queue {
    @discardableResult
    private func tell(_ method: String, _ args: JSON) -> Any? { ask(method, args).flatMap(Core.object) }

    func beginGathering(_ path: String, at place: Int, of total: Int) { tell("beginGathering", ["path": path, "place": place, "total": total]) }
    func nextToGather() -> [Int] { tell("nextToGather", [:]) as? [Int] ?? [] }

    func sent(_ path: String, isElsewhere: Bool, isBusy: Bool, hasMedia: Bool) -> JSON? {
        tell("sent", ["song": ["path": path, "isElsewhere": isElsewhere] as JSON, "isBusy": isBusy, "hasMedia": hasMedia, "shuffling": isShuffling]) as? JSON
    }

    func endFollowing(_ turn: Any) -> Bool { tell("endFollowing", ["turn": turn]) as? Bool ?? false }
    func forSpotify() -> [String] { tell("forSpotify", ["next": next ?? NSNull(), "shuffling": isShuffling]) as? [String] ?? [] }
    func takeFromSpotify(_ theirs: [String]) -> Bool { tell("takeFromSpotify", ["theirs": theirs, "shuffling": isShuffling]) as? Bool ?? false }

    func beginExtending(isVideo: Bool) -> Bool {
        tell("beginExtending", ["repeat": Int(repeats.rawValue), "shuffling": isShuffling, "isVideo": isVideo]) as? Bool ?? false
    }

    func endExtending() -> Bool { tell("endExtending", [:]) as? Bool ?? false }
}
