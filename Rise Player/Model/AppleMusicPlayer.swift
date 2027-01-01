import AppKit
import MusicKit
import os

/// Plays Apple Music through MusicKit, which is the system's own player. It plays for whoever is signed in to the Music
/// app and subscribes. Unlike the core's player it opens no web page. It has one song at a time, and the one that follows,
/// so that there is no gap.
@MainActor
final class AppleMusicPlayer {
    struct Failure: LocalizedError {
        var words: String
        /// The song may well play from somewhere else.
        var playsElsewhere = false
        var errorDescription: String? { words }
    }

    struct Heard { var title: String; var artist: String; var album: String }

    /// It has gone on to what was to follow.
    var wentOn: ((String, Heard) -> Void)?
    var ended: (() -> Void)?
    /// It could not go on with what was paused.
    var broke: ((String) -> Void)?
    /// The station has another song on.
    var stationSong: ((String, Heard) -> Void)?

    private(set) var path: String?
    private var next: String?
    private var turn = 0
    /// The song that played to its end, and still lies ready at its start.
    private var over: String?
    private var entry: String?
    private var stationTitle = ""
    /// The listener paused it, so that it doesn't play is no sign of its end.
    private var isPaused = false
    /// The furthest it has played.
    private var lastTime = 0.0
    private var length = 0.0
    private var speed = 1.0
    private var timer: Timer?
    private var resuming: Task<Void, Never>?
    private var preparing: Task<Void, Never>?
    private var player: ApplicationMusicPlayer { .shared }

    static let stationPrefix = "applemusic://station/", songPrefix = "applemusic://song/"
    var isStation: Bool { path?.hasPrefix(Self.stationPrefix) ?? false }
    #if DEBUG
    /// Checks leave no trace in what the listener has heard.
    static var isCheck = false
    #endif

    // MARK: Opening

    func open(_ path: String, at position: Int64, speed: Double) async throws -> Heard {
        turn += 1
        let turn = turn
        let isReady = over == path && position == 0 && player.queue.entries.count == 1 && player.state.playbackStatus != .playing
        forget()
        if player.state.playbackStatus == .playing { player.pause() }
        try await Self.ask()
        do {
            var plays = false
            if isReady {
                plays = try await answers("play again", 1, within: 2) { try await self.player.play() }
                guard turn == self.turn else { throw CancellationError() }
            }
            if !plays {
                try await start(path, at: position, turn)
            }
        } catch let error where !(error is CancellationError) && (error as? Failure)?.playsElsewhere != false {
            guard turn == self.turn else { throw CancellationError() }
            if let subscription = try? await MusicSubscription.current, !subscription.canPlayCatalogContent {
                throw Failure(words: "Playing Apple Music needs a subscription. Check who is signed in to the Music app.", playsElsewhere: true)
            }
            throw error as? Failure ?? Failure(words: "Apple Music couldn’t play this. \(error.localizedDescription)")
        }
        self.path = path
        self.speed = 1
        set(speed: speed)
        began()
        watch()
        return heard
    }

    private func watch() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer.tolerance = 0.05
        // The next song is also to follow while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// MusicKit now and then never answers, mostly when a song is played again, or says that it failed when it has just lost
    /// its own connection to the system's player. Either way it does play once it is asked anew.
    private func start(_ path: String, at position: Int64, _ turn: Int) async throws {
        var failure: Error?
        var queue = try await Self.queue(for: path)
        guard turn == self.turn else { throw CancellationError() }
        for (attempt, limit) in [(1, 5.0), (2, 5), (3, 10), (4, 10)] {
            do {
                player.queue = queue
                var answered = try await answers("prepare", attempt, within: limit) { try await self.player.prepareToPlay() }
                guard turn == self.turn else { throw CancellationError() }
                if answered {
                    if position > 0 { player.playbackTime = Double(position) / 1000 }
                    answered = try await answers("play", attempt, within: limit) { try await self.player.play() }
                    guard turn == self.turn else { throw CancellationError() }
                }
                if answered { return }
                failure = nil
            } catch let error where (error as NSError).domain == "MPMusicPlayerControllerErrorDomain" {
                guard turn == self.turn else { throw CancellationError() }
                Self.log.error("MusicKit failed: \(error.localizedDescription, privacy: .public), attempt \(attempt)")
                failure = error
            }
            player.stop()
            if failure != nil, attempt < 4 {
                // It says no more than that it failed, also of a song that the listener's country does not have under this number.
                let was = Self.number[path], answer = await Self.lookUp(path)
                guard turn == self.turn else { throw CancellationError() }
                if answer == .missing { throw Failure(words: "Apple Music doesn’t have this song in your country.") }
                if case .other(let own)? = answer, own != was {
                    queue = try await Self.queue(for: path)
                    guard turn == self.turn else { throw CancellationError() }
                    continue
                }
                try? await Task.sleep(for: .seconds(0.5 * Double(attempt)))
                guard turn == self.turn else { throw CancellationError() }
            }
        }
        // Its own words for this are only a number.
        throw Failure(words: failure == nil ? "Apple Music isn’t answering. Try again in a moment." : "Apple Music couldn’t play this song just now. Try again in a moment.", playsElsewhere: true)
    }

    private static let log = Logger(subsystem: "studio.rayne.rise.player", category: "music")

    /// False when it takes longer than a slow connection would. What was asked may then still go on, and is left alone.
    private func answers(_ what: String, _ attempt: Int, within limit: Double, _ work: @escaping @MainActor () async throws -> Void) async throws -> Bool {
        let begun = Date()
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Bool, Error>) in
            var isOver = false
            func finish(_ result: Result<Bool, Error>) {
                guard !isOver else { return }
                isOver = true
                done.resume(with: result)
            }
            Task { @MainActor in
                do { try await work(); finish(.success(true)) } catch { finish(.failure(error)) }
                #if DEBUG
                if Self.isCheck { print("        kit:", what, attempt, String(format: "%.2f", Date().timeIntervalSince(begun))) }
                #endif
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(limit))
                if !isOver { Self.log.error("MusicKit did not answer: \(what, privacy: .public), attempt \(attempt)") }
                #if DEBUG
                if !isOver, Self.isCheck { print("        kit: NO ANSWER", what, attempt, "prepared:", self.player.isPreparedToPlay) }
                #endif
                finish(.success(false))
            }
        }
    }

    /// macOS asks the listener the first time.
    private static func ask() async throws {
        let answer = MusicAuthorization.currentStatus == .notDetermined ? await MusicAuthorization.request() : MusicAuthorization.currentStatus
        guard answer == .authorized else {
            throw Failure(words: "Rise Player isn’t allowed to play Apple Music. Turn it on in System Settings, under Privacy & Security > Media & Apple Music.")
        }
    }

    private static func queue(for path: String) async throws -> ApplicationMusicPlayer.Queue {
        let queue: ApplicationMusicPlayer.Queue
        if path.hasPrefix(stationPrefix) {
            queue = .init(for: [try station(String(path.dropFirst(stationPrefix.count)))])
        } else {
            queue = .init(for: [try await song(path)])
        }
        #if DEBUG
        if isCheck, #available(macOS 26.4, *) { queue.affectsListeningHistory = false }
        #endif
        return queue
    }

    /// The number that was last played for a path.
    private static var number: [String: String] = [:]

    private static func lookUp(_ path: String) async -> AppleStore.Answer? {
        guard let id = await catalogueNumber(path) else { return nil }
        return await AppleStore.look(up: id, details(path))
    }

    private static func details(_ path: String) -> OnlinePlayback.Details? { Streaming.shared.call(OnlinePlayback.Details.self, "openingDetails", ["path": path]) }

    /// The number of a song in the catalogue, also for one of the listener's library.
    private static func catalogueNumber(_ path: String) async -> String? {
        guard path.hasPrefix(songPrefix) else { return nil }
        let id = String(path.dropFirst(songPrefix.count))
        return id.hasPrefix("i.") ? await Streaming.shared.ask(String.self, "catalogSongId", ["libraryId": id]) : id
    }

    /// MusicKit takes a song as Apple's servers describe it. All that it needs is the number; it finds the rest itself.
    /// So nothing has to be asked with a developer token.
    private static func song(_ path: String) async throws -> Song {
        let details = details(path)
        guard var id = await catalogueNumber(path) else {
            // MusicKit plays few of the library as such, but the catalogue has most of them.
            if let details, let own = await inLibrary(details) { return own }
            throw Failure(words: "This song of your library couldn’t be found in Apple Music. Check in Settings that you’re signed in.")
        }
        id = AppleStore.number(for: id)
        number[path] = id
        return try item(["id": id, "type": "songs", "attributes": [
            "name": details?.title ?? "", "artistName": details?.artist ?? "", "albumName": details?.album ?? "", "genreNames": [String](),
            "durationInMillis": details?.duration ?? 0, "playParams": ["id": id, "kind": "song"],
        ] as JSON])
    }

    /// The song in the Music app's library on this Mac.
    private static func inLibrary(_ song: OnlinePlayback.Details) async -> Song? {
        var request = MusicLibraryRequest<Song>()
        request.filter(matching: \.title, equalTo: song.title)
        return try? await request.response().items.first { $0.artistName.caseInsensitiveCompare(song.artist) == .orderedSame }
    }

    private static func station(_ id: String) throws -> Station {
        try item(["id": id, "type": "stations", "attributes": [
            "name": "Station", "url": "https://music.apple.com/station/\(id)", "isLive": false, "mediaKind": "audio",
            "playParams": ["id": id, "kind": "radioStation", "format": "tracks", "stationHash": "", "mediaType": 0] as JSON,
        ] as JSON])
    }

    private static func item<T: Decodable>(_ value: JSON) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value))
    }

    // MARK: What follows

    /// Has a song follow without a gap, or nothing.
    func prepare(_ path: String?) {
        let path = path.flatMap { $0.hasPrefix(Self.songPrefix) && !isStation ? $0 : nil }
        guard self.path != nil, path != next else { return }
        next = path
        preparing?.cancel()
        let turn = turn
        preparing = Task {
            dropFollowing()
            // There is time to see whether the listener's country has it under this number.
            if let path { _ = await Self.lookUp(path) }
            guard let path, !Task.isCancelled, let song = try? await Self.song(path), !Task.isCancelled, turn == self.turn, next == path else { return }
            // Without it there is a short gap, as the app then opens the next one itself.
            do { try await player.queue.insert(song, position: .tail) } catch { if next == path { next = nil } }
            // It was changed while this one was added.
            if turn == self.turn, next != path { dropFollowing(but: next == nil ? 0 : 1) }
        }
    }

    /// Takes away what comes after the song that plays, but for the last few.
    private func dropFollowing(but kept: Int = 0) {
        let entries = player.queue.entries
        guard let at = entries.firstIndex(where: { $0.id == entry }), at + 1 + kept < entries.count else { return }
        player.queue.entries.removeSubrange((at + 1)..<(entries.count - kept))
    }

    // MARK: While it plays

    private var heard: Heard {
        guard let now = player.queue.currentEntry else { return Heard(title: "", artist: "", album: "") }
        if case .song(let song)? = now.item { return Heard(title: song.title, artist: song.artistName, album: song.albumTitle ?? "") }
        return Heard(title: now.title, artist: now.subtitle ?? "", album: "")
    }

    private func began() {
        let now = player.queue.currentEntry
        entry = now?.id
        if case .song(let song)? = now?.item { length = song.duration ?? 0 } else { length = 0 }
        lastTime = 0
    }

    private func look() {
        guard let path else { return }
        let isPlaying = player.state.playbackStatus == .playing, time = player.playbackTime, now = player.queue.currentEntry
        if isPlaying { isPaused = false }
        if isStation {
            let title = now?.title ?? ""
            if !title.isEmpty, title != stationTitle {
                stationTitle = title
                began()
                stationSong?(path, heard)
            }
            return
        }
        if length == 0, case .song(let song)? = now?.item { length = song.duration ?? 0 }
        if isPlaying, let now, now.id != entry, let next {
            self.path = next
            self.next = nil
            began()
            wentOn?(next, heard)
        } else if isPlaying {
            lastTime = time
        } else if !isPaused, now == nil || (now?.id != entry ? next == nil : length > 0 && lastTime > length - 2 && (time < 1 || time > length - 0.5)) {
            // At the end it rests at the start of the first song.
            let path = path
            forget()
            over = path
            ended?()
        }
    }

    /// Where it is, in milliseconds. A station has no length.
    var state: (playing: Bool, position: Int64, duration: Int64) {
        (player.state.playbackStatus == .playing, Int64(max(0, player.playbackTime) * 1000), isStation ? 0 : Int64(length * 1000))
    }

    // MARK: Control

    func toggle() {
        if player.state.playbackStatus == .playing {
            isPaused = true
            return player.pause()
        }
        guard path != nil else { return again?() ?? () }
        resume()
    }

    /// After a long pause the system's player may have let go of the song, or not answer. It is then opened anew where it was.
    private func resume() {
        guard resuming == nil, let path else { return }
        let turn = turn, at = isStation ? 0 : Int64(max(lastTime, player.playbackTime) * 1000)
        resuming = Task {
            defer { if turn == self.turn { resuming = nil } }
            if (try? await answers("go on", 1, within: 3) { try await self.player.play() }) == true { return }
            guard turn == self.turn, player.state.playbackStatus != .playing else { return }
            // What it has open meanwhile is no sign that the song is over.
            timer?.invalidate()
            let following = next
            preparing?.cancel()
            (next, preparing) = (nil, nil)
            do {
                try await start(path, at: at, turn)
                guard turn == self.turn else { return }
                began()
                lastTime = Double(at) / 1000
                if speed != 1 { player.state.playbackRate = Float(speed) }
                watch()
                prepare(following)
            } catch {
                guard turn == self.turn else { return }
                watch()
                broke?((error as? Failure)?.words ?? "Apple Music couldn’t go on with this. \(error.localizedDescription)")
            }
        }
    }

    /// The song had ended, and the listener plays it once more.
    var again: (() -> Void)?

    func seek(to ms: Int64) {
        guard !isStation else { return }
        player.playbackTime = Double(ms) / 1000
        lastTime = Double(ms) / 1000
    }

    func set(speed: Double) {
        guard speed != self.speed else { return }
        self.speed = speed
        player.state.playbackRate = Float(speed)
    }

    func skip() { Task { try? await player.skipToNextEntry() } }

    func stop() {
        turn += 1
        forget()
        player.stop()
    }

    private func forget() {
        timer?.invalidate()
        timer = nil
        preparing?.cancel()
        preparing = nil
        resuming?.cancel()
        resuming = nil
        (path, next, entry, stationTitle, over) = (nil, nil, nil, "", nil)
        (isPaused, lastTime, length) = (false, 0, 0)
    }
}
