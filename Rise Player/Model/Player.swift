import AppKit
import Combine
import MediaPlayer

struct NowPlaying: Equatable {
    var path: String
    var title: String
    var artist: String
    var album: String
    var isVideo: Bool

    var artistAlbum: String { [artist, album].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct Chapter: Decodable {
    var title: String
    var timeMs: Double
    var isIntro: Bool
    var endMs: Double
}

/// What is playing, for every part of the window to follow.
@MainActor
final class Player {
    static let shared = Player()

    @Published private(set) var now: NowPlaying?
    @Published private(set) var isPlaying = false
    @Published private(set) var isBusy = false
    @Published private(set) var position: Int64 = 0
    @Published private(set) var duration: Int64 = 0
    @Published private(set) var volume = 100
    @Published private(set) var isMuted = false
    @Published private(set) var speed = 1.0
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent: NSColor?
    @Published private(set) var subtitles: [String] = []
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var videoSize = NSSize.zero
    /// Goes up whenever the queue, its order, shuffle or repeat is different.
    @Published private(set) var queueVersion = 0
    /// Another device plays instead, by this name.
    @Published private(set) var castsTo: String?
    /// The opening of a series is on, and can be left out.
    @Published private(set) var offersSkip = false

    let queue = Queue()
    let clock = LyricsClock()
    private(set) var engine: Engine?
    private(set) var screen: Screen?
    /// What plays when mpv does not.
    private(set) lazy var online = OnlinePlayback(self)
    private var turn = 0
    private var ticks = 0
    private var timer: Timer?
    private var settingObserver: Any?
    private var place: JSON = [:]
    private(set) var opened: Opened?
    /// Something was opened by the listener, rather than following by itself.
    private var isFirst = true

    private init() {
        volume = Settings.shared.int("Player.Volume")
        if Settings.shared.bool("Player.Speed.Keep") { speed = Double(Settings.shared.int("Player.Speed.Percent")) / 100 }
        settingObserver = NotificationCenter.default.addObserver(forName: .settingChanged, object: nil, queue: .main) { [weak self] note in
            let key = note.object as? String ?? ""
            MainActor.assumeIsolated { self?.apply(key) }
        }
        setUpRemote()
    }

    /// mpv is only started once there is something to play.
    @discardableResult
    func ready() -> Engine? {
        if let engine { return engine }
        do {
            let engine = try Engine()
            engine.happened = { [weak self] event in MainActor.assumeIsolated { self?.happened(event) } }
            engine.call("setHardwareDecoding", ["on": Settings.shared.bool("Player.Video.Hardware")])
            self.engine = engine
            Picture.shared.applyFit()
            if speed != 1 { engine.call("setSpeed", ["speed": speed]) }
            // Chosen before there was anything to play.
            if volume > 100 { engine.call("setVolume", ["percent": volume]) }
            if isMuted { engine.call("setMuted", ["on": true]) }
            leavesVolume = false
            loudness()
            screen = Screen(engine)
            engine.call("set", ["name": "secondary-sub-visibility", "value": "no"])
        } catch {
            Notices.show("Can’t play this", error.localizedDescription, symbol: "exclamationmark.triangle")
        }
        return engine
    }

    /// Only while something is open: nothing has to be looked at before and after that.
    private func startClock(every seconds: Double = 0.25) {
        guard timer?.timeInterval != seconds else { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = seconds / 5
        // Goes on while a menu is open or a slider is held.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: Opening

    func play(_ paths: [String], at index: Int = 0, shuffled: Bool = false) {
        guard !paths.isEmpty, ready() != nil else { return }
        if online.lookUp(paths, instead: true, { self.play($0, shuffled: shuffled) }) { return }
        online.forgetLinks()
        opening?.cancel()
        queue.isShuffling = shuffled && paths.count > 1
        queue.stopsAfter = false
        queue.replace(paths, at: shuffled ? .random(in: paths.indices) : index)
        forgetEdits()
        openCurrent()
    }

    /// Opens files or folders from outside the library.
    func open(_ urls: [URL]) {
        opening?.cancel()
        // A folder may hold thousands, or be on a disk that sleeps.
        opening = Task {
            let paths = await Self.list("media.droppedToQueue", ["paths": urls.map(\.path)])
            guard !Task.isCancelled else { return }
            guard let first = paths.first else {
                return Notices.show("Nothing to play", "None of these are files Rise Player can open.", symbol: "questionmark.folder")
            }
            opening = nil
            play(paths)
            // One file by itself brings the rest of its folder.
            guard paths.count == 1, urls.first?.path == first, Settings.shared.bool("Player.QueueFolder") else { return }
            let files = await Self.list("media.filesIn", ["folder": (first as NSString).deletingLastPathComponent])
            guard files.contains(first), queue.files == [first] else { return }
            queue.fill(around: first, with: files)
            if !isBusy { prepareNext() }
            queueChanged()
        }
    }

    private var opening: Task<Void, Never>?

    private nonisolated static func list(_ method: String, _ args: JSON) async -> [String] {
        await Task.detached { (try? Core.call(method, args)).flatMap(Core.object) as? [String] ?? [] }.value
    }

    func open(address: String) -> String? { online.open(address: address.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func openCurrent(at start: Int64? = nil) {
        guard let engine, let path = queue.current else { return }
        if castsTo != nil { castsTo = nil; Casting.shared.ended() }
        turn += 1
        let turn = turn
        remember()
        show(path)
        startClock()
        engine.call("beginOpen")
        isBusy = true
        position = 0
        subtitles = []
        clock.jump(-1)
        queueChanged()
        engine.call("setRepeats", ["on": repeatsSong])

        var from = start ?? 0
        var offered: Int64?
        if start == nil {
            switch Settings.shared.resume(path) {
            case .fromStart: break
            case .seek(let ms): from = ms
            case .offer(let ms): offered = ms
            }
        }
        let settings = Settings.shared
        let languages = (settings.languages("Player.Tracks.PreferredAudio").joined(separator: ","), settings.languages("Player.Tracks.PreferredSubtitles").joined(separator: ","))
        Task {
            do {
                let opened = try await online.load(path, at: from, languages: languages, in: engine)
                guard turn == self.turn else { return }
                isBusy = false
                self.opened = opened
                began(opened, path)
                if let offered { offer(offered, path) }
            } catch {
                guard turn == self.turn, (error as? CoreError)?.isCancelled != true, !(error is CancellationError) else { return }
                isBusy = false
                if let other = error as? OnlinePlayback.Instead {
                    queue.replace(song: path, with: other.path)
                    Notices.show("Playing it from somewhere else", other.why, symbol: "arrow.triangle.branch")
                    return openCurrent(at: 0)
                }
                failed(path, error.localizedDescription)
            }
        }
    }

    private func offer(_ ms: Int64, _ path: String) {
        Notices.show("Carry on where you left off?", "You were at \(Format.time(ms)).", symbol: "clock.arrow.circlepath", action: "Resume") {
            if Player.shared.now?.path == path { Player.shared.seek(to: ms) }
        }
    }

    /// Shows a song at once, with what the library knows of it.
    private func show(_ path: String) {
        let known = Library.shared.recent()?.rows(for: [path]).first
        let told = online.details(of: path)
        var title = told?.title ?? known?.title ?? (path as NSString).lastPathComponent
        // Until a stream has said what it is called, where it comes from says more than its whole address.
        if title.hasPrefix("http"), let host = URL(string: path)?.host { title = host }
        now = NowPlaying(path: path, title: title, artist: told?.artist ?? known?.artist ?? "", album: told?.album ?? known?.album ?? "",
                         isVideo: told?.isVideo ?? known?.isVideo ?? Core.isVideo(path))
        duration = told?.duration ?? known?.durationMs ?? 0
        chapters = []
        place = [:]
        offersSkip = false
        // The next one tells its own.
        videoSize = .zero
        showPicture(of: path)
        if isUnnamed { online.findName(path) }
    }

    /// It is called after its service, for want of its own name. Its artist may be known by then.
    var isUnnamed: Bool { now.map { RecentNames.isUnnamed($0.title, $0.path) } ?? false }

    private func showPicture(of path: String) {
        Task {
            let picture = await Artwork.shared.picture(for: path, .large)
            var colour = await Artwork.shared.accent(of: path)
            if colour == nil, let picture { colour = await Self.colour(of: picture) }
            guard now?.path == path else { return }
            artwork = picture
            accent = colour
            updateNowPlayingInfo()
        }
    }

    /// A video has no cover to pick a colour from, but there is a still of it.
    private nonisolated static func colour(of picture: NSImage) async -> NSColor? {
        guard let still = picture.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .jpeg, properties: [:]) else { return nil }
        return ((try? Core.call("colour.ofPlaying", body: still)).flatMap(Core.object) as? NSNumber).map { NSColor(rgb: $0.intValue) }
    }

    private func began(_ opened: Opened, _ path: String) {
        guard var item = now else { return }
        item.isVideo = opened.isVideo
        if isUnnamed, !opened.title.isEmpty { item.title = opened.title }
        if item.artist.isEmpty { item.artist = opened.metadata.artist }
        if item.album.isEmpty { item.album = opened.metadata.album }
        if !opened.title.isEmpty, item.title == (path as NSString).lastPathComponent || (item.title == URL(string: path)?.host && opened.title != path) { item.title = opened.title }
        if item != now { now = item }
        settled(item)
        online.name(path)
    }

    /// What is done once an item plays, however it came to.
    private func settled(_ item: NowPlaying) {
        prepareNext()
        tick()
        Settings.shared.record(RecentItem(path: item.path, title: item.title, artist: item.artist, album: item.album, isVideo: item.isVideo))
        let length = Double(duration)
        if let data = try? JSONSerialization.data(withJSONObject: engine?.call("chapters", ["durationMs": length]) ?? []) {
            chapters = (try? JSONDecoder().decode([Chapter].self, from: data)) ?? []
        }
        Sound.shared.began()
        Picture.shared.began(item, isFirst: isFirst)
        isFirst = false
        updateNowPlayingInfo()
        online.shareQueue()
        SmartQueue.extend(self)
        // Opening a song, and its covers, leaves about as much behind as stays in use.
        Spare.giveBack(after: 4)
    }

    private func failed(_ path: String, _ why: String) {
        Notices.show("Couldn’t play “\(now?.path == path && now?.title != path ? now?.title ?? "" : (path as NSString).lastPathComponent)”", Discs.why(path) ?? why, symbol: "exclamationmark.triangle")
        isPlaying = false
    }

    private func prepareNext() {
        let next = queue.next
        // mpv only goes on by itself to what it can play as it is.
        let isOnline = online.getReady(next)
        engine?.call("setNext", ["next": isOnline ? NSNull() : next.map { ["path": $0] as JSON } ?? NSNull()])
    }

    private func happened(_ event: PlayerEvent) {
        switch event {
        case .completed:
            // It says so too when it is told to stop for a service's player.
            if online.service == nil { ended() }
        case .advanced(let path): wentOn(to: path)
        case .failed(let path, let why):
            if path == now?.path, !isBusy { failed(path, why) }
        case .size(let width, let height):
            videoSize = NSSize(width: width, height: height)
            Picture.shared.sized(videoSize)
        }
    }

    /// The next song has begun by itself.
    func wentOn(to path: String) {
        // What the listener opened meanwhile counts, not what would have followed.
        guard !isBusy, queue.wentOn(to: path) else { return }
        show(path)
        clock.jump(-1)
        queueChanged()
        if let now { settled(now) }
    }

    func ended() {
        guard !isBusy else { return }
        switch queue.atEnd() {
        case .replay: openCurrent(at: 0)
        case .advance: if queue.step(forward: true) { openCurrent() }
        case .stop:
            queue.stopsAfter = false
            repeatChanged()
            tick()
        }
    }

    // MARK: What the online side tells

    func look() { tick() }
    func openAgain() { openCurrent() }
    func broke(_ why: String) { if let now, !isBusy { failed(now.path, why) } }

    /// Starts the first song of a list whose others are still looked up.
    func start(gathering path: String, at place: Int, of total: Int) -> Bool {
        guard ready() != nil else { return false }
        queue.isShuffling = false
        queue.beginGathering(path, at: place, of: total)
        forgetEdits()
        openCurrent()
        return true
    }

    /// Adds a song that was looked up. False when the listener plays something else by now.
    func gathered(_ path: String?, at place: Int) -> Bool {
        let done = queue.gather(path, at: place)
        guard done == .appended || done == .inserted else { return done != .over }
        forgetEdits()
        if queue.isShuffling, done == .inserted { queue.setShuffle(true) }
        if !isBusy { prepareNext() }
        queueChanged()
        return true
    }

    /// Something else is on at the same place, such as a station's next song, or only now is it known what it is called.
    func retitle(_ path: String, title: String, artist: String, album: String, picture: String? = nil) {
        guard var item = now, item.path == path else { return }
        (item.title, item.artist, item.album) = (title, artist, album)
        Artwork.shared.forget(path)
        if item != now { now = item }
        // What it was recorded as may not have been its name. A station keeps its own.
        if !RecentNames.isUnnamed(title, path), Settings.shared.recent().contains(where: { $0.path == path && RecentNames.isUnnamed($0.title, path) }) {
            Settings.shared.rename([path: (title, artist, album)])
        }
        showPicture(of: path)
        updateNowPlayingInfo()
    }

    /// A radio station says what is on as it goes, mostly as “Artist - Title”.
    private func hear(_ engine: Engine, _ item: NowPlaying) {
        guard let text = (engine.call("metadata") as? JSON)?["mediaTitle"] as? String, !text.isEmpty, text != item.path,
              text != (item.path as NSString).lastPathComponent else { return }
        let parts = text.range(of: " - ").map { (String(text[..<$0.lowerBound]), String(text[$0.upperBound...])) } ?? ("", text)
        guard parts.1 != item.title || parts.0 != item.artist, !parts.1.isEmpty else { return }
        now?.artist = parts.0
        now?.title = parts.1
        updateNowPlayingInfo()
    }

    func take(fromSpotify theirs: [String]) {
        guard queue.takeFromSpotify(theirs) else { return }
        forgetEdits()
        queue.isShuffling = false
        prepareNext()
        queueChanged()
    }

    // MARK: The clock

    private func tick() {
        guard let engine, let now else { return }
        let state = online.state ?? engine.state
        if isPlaying != state.playing {
            isPlaying = state.playing
            updateNowPlayingInfo()
        }
        if !isBusy {
            if position != state.position_ms { position = state.position_ms }
            // What a live stream has of itself so far is not its length.
            let isLive = online.service == nil && !state.seekable && now.path.contains("://")
            let length = isLive ? 0 : state.duration_ms
            if length > 0 || isLive, duration != length {
                duration = length
                updateNowPlayingInfo()
            }
            if isLive, ticks % 8 == 0 { hear(engine, now) }
            clock.sample(state.position_ms, playing: state.playing)
            if chapters.contains(where: \.isIntro) { followChapters() }
        }
        ticks += 1
        // While it is paused there is little to see. What starts it again looks at once.
        if timer != nil { startClock(every: state.playing || isBusy || now.isVideo || showsMacVolume || online.service != nil ? 0.25 : 1) }
        if showsMacVolume || AirPlay.shared.isHeard, ticks % 4 == 0 { followMacVolume(online.service == .appleMusic) }
        if now.isVideo, let readings = engine.readings(video: true) {
            let lines = [readings.secondSubtitle, readings.subtitle].filter { !$0.isEmpty }
            if lines != subtitles { subtitles = lines }
        }
        if ticks % 20 == 0 {
            if state.playing { remember() }
            if now.isVideo { engine.call("followSubtitles") }
        }
    }

    /// `of` is `audio`, `subtitles` or `secondSubtitles`; none turns it off.
    func choose(track: Int?, of kind: String) {
        engine?.call("chooseTrack", ["of": kind, "track": track ?? NSNull()])
        // mpv draws those that are pictures itself, and only once it is told to.
        engine?.call("followSubtitles")
        if kind == "secondSubtitles" {
            let isPicture = engine?.tracks.contains { $0.id == track && $0.kind.hasPrefix("subtitle") && $0.isPicture == true } ?? false
            engine?.call("set", ["name": "secondary-sub-visibility", "value": isPicture ? "yes" : "no"])
        }
        tick()
    }

    func add(track file: String, of kind: String) {
        engine?.call("addTrack", ["of": kind, "file": file])
        engine?.call("followSubtitles")
    }

    private func followChapters() {
        let spans = chapters.map { ["timeMs": $0.timeMs, "endMs": $0.endMs, "isIntro": $0.isIntro] as JSON }
        let before: JSON = place.isEmpty ? ["current": NSNull(), "intro": NSNull(), "shownFromMs": position, "offersSkip": false] : place
        let args: JSON = ["chapters": spans, "position": position, "speed": speed, "before": before]
        place = (try? Core.call("playback.followChapters", args)).flatMap(Core.object) as? JSON ?? [:]
        let offers = place["offersSkip"] as? Bool ?? false
        if offers != offersSkip { offersSkip = offers }
    }

    /// Goes to the end of the opening.
    func skipIntro() {
        guard let intro = chapters.last(where: { $0.isIntro && $0.timeMs <= Double(position) && Double(position) < $0.endMs }) else { return }
        seek(to: Int64(intro.endMs))
        offersSkip = false
    }

    /// Goes to the chapter after this one, or back to where this or the one before started.
    func stepChapter(forward: Bool) {
        let args: JSON = ["starts": chapters.map(\.timeMs), "position": Double(position), "isForward": forward]
        let to = (try? Core.call("playback.chapterJump", args)).flatMap(Core.object) as? NSNumber
        if let to { seek(to: to.int64Value) }
    }

    private func remember() {
        guard let now, !isBusy, position > 0, duration > 0 else { return }
        Settings.shared.left(now.path, at: position, of: duration)
    }

    // MARK: Transport

    func togglePause() {
        guard now != nil else { return }
        if castsTo != nil { Casting.shared.stop() }
        if !online.togglePause() { engine?.call("togglePause") }
        tick()
    }

    func seek(to ms: Int64) {
        let target = max(0, duration > 0 ? min(ms, duration) : ms)
        position = target
        clock.jump(target)
        if !online.seek(to: target) { engine?.call("seek", ["positionMs": target]) }
        updateNowPlayingInfo()
    }

    func skip(forward: Bool) {
        let seconds = Settings.shared.int(forward ? "Player.Seek.ForwardSeconds" : "Player.Seek.BackSeconds")
        move(by: forward ? seconds : -seconds)
    }

    func move(by seconds: Int) { if now != nil { seek(to: position + Int64(seconds) * 1000) } }

    func setPlaying(_ on: Bool) { if on != isPlaying { togglePause() } }

    /// What is heard moves to another device, or comes back.
    func cast(to name: String?) {
        castsTo = nil
        if name != nil, isPlaying { togglePause() }
        castsTo = name
        tick()
    }

    /// A station has a next song, though the queue has none.
    var hasNext: Bool { queue.canStep.next || online.goesOn }

    func next() { if online.skip() { return }; if queue.step(forward: true) { AirPlay.shared.drop(); openCurrent() } }

    func previous() {
        if Settings.shared.bool("Player.PreviousRestarts"), position > 3000 { return seek(to: 0) }
        if queue.step(forward: false) { AirPlay.shared.drop(); openCurrent() } else { seek(to: 0) }
    }

    /// Where it is heard, when that is not where this Mac plays.
    var elsewhere: String? { castsTo ?? online.playsOn ?? AirPlay.shared.name }

    /// The name mpv has for what it is to play through.
    static var engineDevice: String {
        let chosen = Settings.shared.string("Player.AudioDevice")
        return AirPlay.shared.isOn ? AirPlay.engineName : chosen.isEmpty ? "auto" : chosen
    }

    /// The listener chose other speakers in the system's list.
    func airPlayChanged(from place: Int64, switched: Bool) {
        if switched {
            engine?.call("setAudioDevice", ["name": Self.engineDevice])
            followMacVolume(online.service == .appleMusic)
        }
        // What was handed over to the speakers before is lost, so it goes on from where it was heard.
        if now != nil, online.service == nil, duration > 0 { engine?.call("seek", ["positionMs": place]) }
        tick()
    }

    /// The player's own volume, while it shows the Mac's.
    private var ownVolume: (level: Int, isMuted: Bool)?
    var showsMacVolume: Bool { ownVolume != nil }

    /// MusicKit plays as loud as the Mac does, so that is what the volume is for as long.
    func followMacVolume(_ on: Bool) {
        // An AirPlay speaker has a volume of its own, for whatever plays there.
        if on || AirPlay.shared.isHeard {
            if ownVolume == nil { ownVolume = (volume, isMuted) }
            loudness()
            let (level, muted) = (MacVolume.percent ?? 100, MacVolume.isMuted)
            if level != volume { volume = level }
            if muted != isMuted { isMuted = muted }
        } else if let own = ownVolume {
            ownVolume = nil
            (volume, isMuted) = (own.level, own.isMuted)
            loudness()
        }
    }

    /// mpv plays as loud as it can where the speakers see to the volume.
    private func loudness() {
        let isTheirs = AirPlay.shared.isHeard
        guard isTheirs != leavesVolume else { return }
        leavesVolume = isTheirs
        engine?.call("setVolume", ["percent": isTheirs ? 100 : ownVolume?.level ?? volume])
        engine?.call("setMuted", ["on": isTheirs ? false : ownVolume?.isMuted ?? isMuted])
    }
    private var leavesVolume = false

    /// How loud a helper is to play, which is not what is shown while the speakers see to that.
    var helperVolume: (level: Int, isMuted: Bool) { AirPlay.shared.isHeard ? (100, false) : ownVolume ?? (volume, isMuted) }
    func relayChanged() {
        followMacVolume(online.service == .appleMusic)
        online.setUp()
        tick()
    }

    func setVolume(_ percent: Int) {
        if showsMacVolume {
            MacVolume.set(percent)
            if percent > 0, isMuted { MacVolume.mute(false) }
            return followMacVolume(online.service == .appleMusic)
        }
        let limit = 100 + Settings.shared.int("Player.Volume.BoostPercent")
        volume = min(max(percent, 0), limit)
        engine?.call("setVolume", ["percent": volume])
        online.setUp()
        if isMuted, percent > 0 { toggleMute() }
        // The setting itself ends at 100: a boost is not kept for next time.
        Settings.shared.set("Player.Volume", min(volume, 100))
    }

    func nudgeVolume(up: Bool) {
        let step = Settings.shared.int("Player.VolumeStep")
        setVolume(volume + (up ? step : -step))
    }

    func toggleMute() {
        if showsMacVolume {
            MacVolume.mute(!isMuted)
            return followMacVolume(online.service == .appleMusic)
        }
        isMuted.toggle()
        engine?.call("setMuted", ["on": isMuted])
        online.setUp()
    }

    private func setSpeed(_ value: Double) {
        speed = value
        engine?.call("setSpeed", ["speed": value])
        online.setUp(speed: value)
        updateNowPlayingInfo()
    }

    /// The listener's own choice, which is kept when they want that.
    func choose(speed value: Double) {
        let value = min(max(value, 0.1), 4)
        setSpeed(value)
        if Settings.shared.bool("Player.Speed.Keep") { Settings.shared.set("Player.Speed.Percent", Int((value * 100).rounded())) }
    }

    func stepSpeed(faster: Bool) {
        let next = (try? Core.call("playback.nextSpeed", ["speed": speed, "faster": faster])).flatMap(Core.object) as? NSNumber
        if let next { choose(speed: next.doubleValue) }
    }

    func toggleShuffle() {
        queue.setShuffle(!queue.isShuffling)
        forgetEdits()
        prepareNext()
        queueChanged()
    }

    func cycleRepeat() {
        queue.nextRepeat()
        repeatChanged()
    }

    func setRepeat(_ mode: RepeatMode) {
        queue.repeats = mode
        repeatChanged()
    }

    func toggleStopAfter() {
        queue.stopsAfter.toggle()
        repeatChanged()
    }

    /// The player repeats a song by itself, and would not stop after it.
    private var repeatsSong: Bool { queue.repeats == .one && !queue.stopsAfter }

    private func repeatChanged() {
        engine?.call("setRepeats", ["on": repeatsSong])
        prepareNext()
        queueChanged()
    }

    func stop() {
        remember()
        opening?.cancel()
        turn += 1
        engine?.ask()
        engine?.call("cancelLoad")
        engine?.call("stop")
        online.forgetLinks()
        online.leave()
        queue.clear()
        queue.stopsAfter = false
        forgetEdits()
        castsTo = nil
        Casting.shared.ended()
        opened = nil
        chapters = []
        offersSkip = false
        now = nil
        timer?.invalidate()
        timer = nil
        position = 0
        duration = 0
        videoSize = .zero
        artwork = nil
        accent = nil
        isPlaying = false
        isBusy = false
        subtitles = []
        queueChanged()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    func shutDown() {
        remember()
        Casting.shared.endNow()
        online.close()
        timer?.invalidate()
        screen?.close()
        screen = nil
        engine?.shutDown()
    }

    // MARK: The queue

    /// Songs of the queue have the names now that they lacked.
    func namesChanged() {
        queueVersion += 1
        guard let now, let known = Library.shared.recent()?.rows(for: [now.path]).first, !known.title.isEmpty, known.title != now.title,
              now.title == (now.path as NSString).lastPathComponent else { return }
        self.now = NowPlaying(path: now.path, title: known.title, artist: known.artist, album: known.album, isVideo: now.isVideo)
    }

    private func queueChanged() {
        queueVersion += 1
        let centre = MPRemoteCommandCenter.shared()
        centre.nextTrackCommand.isEnabled = hasNext
        centre.changeShuffleModeCommand.currentShuffleType = queue.isShuffling ? .items : .off
        centre.changeRepeatModeCommand.currentRepeatType = [.off: .off, .all: .all, .one: .one][queue.repeats] ?? .off
    }

    func enqueue(_ paths: [String], next: Bool) {
        guard now != nil else { return play(paths) }
        if online.lookUp(paths, instead: false, { self.enqueue($0, next: next) }) { return }
        queue.add(paths, next: next)
        forgetEdits()
        prepareNext()
        queueChanged()
        let count = paths.count == 1 ? "1 item" : "\(paths.count) items"
        Notices.show(next ? "Playing next" : "Added to queue", count, symbol: next ? "text.line.first.and.arrowtriangle.forward" : "text.badge.plus")
    }

    /// Adds to the end without saying so.
    func append(_ paths: [String]) {
        queue.add(paths, next: false)
        forgetEdits()
        prepareNext()
        queueChanged()
    }

    func jump(to position: Int) {
        queue.jump(to: position)
        openCurrent()
    }

    /// Changes the queue so that the listener can take it back, and have it again after that.
    private func edit(_ name: String, _ change: @escaping () -> Bool) {
        guard change() else { return }
        prepareNext()
        queueChanged()
        queueUndo?.registerUndo(withTarget: self) { player in
            MainActor.assumeIsolated {
                guard player.queue.undo() else { return }
                player.prepareNext()
                player.queueChanged()
                player.queueUndo?.registerUndo(withTarget: player) { player in MainActor.assumeIsolated { player.edit(name, change) } }
                player.queueUndo?.setActionName(name)
            }
        }
        if queueUndo?.isUndoing != true { queueUndo?.setActionName(name) }
    }

    /// The core only knows how to take back the last change, and not once songs came in after it.
    private func forgetEdits() { queueUndo?.removeAllActions(withTarget: self) }

    private var queueUndo: UndoManager? { RootViewController.current?.view.window?.undoManager }

    func removeFromQueue(_ positions: [Int], as name: String = "Remove from Queue") {
        guard !positions.isEmpty else { return }
        if Set(positions).count >= queue.files.count { return stop() }
        edit(name) { [weak self] in
            guard let self else { return false }
            let removal = queue.remove(positions)
            if removal == .currentRemoved { openCurrent() }
            return removal != .nothing
        }
    }

    func arrange(_ order: [Int], as name: String = "Move") {
        edit(name) { [queue] in queue.edit(order) }
    }

    func undoQueue() {
        // The menu bar's Undo knows of the change too, so it has to be the one to take it back.
        if let undo = queueUndo, undo.canUndo { return undo.undo() }
        guard queue.undo() else { return }
        prepareNext()
        queueChanged()
    }

    // MARK: Settings

    private func apply(_ key: String) {
        let settings = Settings.shared
        switch key {
        case "Player.Video.Hardware": engine?.call("setHardwareDecoding", ["on": settings.bool(key)])
        case "Player.Video.Fill": Picture.shared.applyFit()
        case "Player.AudioDevice": engine?.call("setAudioDevice", ["name": Self.engineDevice])
        case "Player.SmartVolume":
            engine?.call("setSmartVolume", ["on": settings.bool(key)])
            online.setUp()
        case "Player.Volume.BoostPercent":
            engine?.call("setVolumeBoost", ["percent": settings.int(key)])
            let limit = 100 + settings.int(key)
            if volume > limit, !showsMacVolume {
                volume = limit
                engine?.call("setVolume", ["percent": limit])
            }
        case "Player.Crossfade.Enabled", "Player.Crossfade.Seconds":
            engine?.call("setCrossfade", ["seconds": Engine.crossfade])
            online.setUp()
        case "Player.Stream.Quality", "Player.Stream.BrowserCookies":
            // From the next video on; the one that plays keeps its own.
            let options = Engine.options
            for name in ["ytdl-raw-options", "ytdl-format"] { engine?.call("set", ["name": name, "value": options[name] as? String ?? ""]) }
        case "Player.Stream.Enabled":
            if !settings.bool(key), let now, now.path.contains(":"), !now.path.hasPrefix("/"), Core.source(of: now.path).isOnline { stop() }
        case "Player.Speed.Keep": if settings.bool(key) { settings.set("Player.Speed.Percent", Int((speed * 100).rounded())) }
        case "Player.Speed.Percent":
            let kept = Double(settings.int(key)) / 100
            if settings.bool("Player.Speed.Keep"), abs(kept - speed) > 0.001 { setSpeed(kept) }
        default: break
        }
    }

    // MARK: The rest of the Mac

    private func setUpRemote() {
        let centre = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ act: @escaping (Player) -> Void) {
            command.addTarget { _ in
                DispatchQueue.main.async { act(.shared) }
                return .success
            }
        }
        on(centre.togglePlayPauseCommand) { $0.togglePause() }
        on(centre.playCommand) { if !$0.isPlaying { $0.togglePause() } }
        on(centre.pauseCommand) { if $0.isPlaying { $0.togglePause() } }
        on(centre.nextTrackCommand) { $0.next() }
        on(centre.previousTrackCommand) { $0.previous() }
        on(centre.stopCommand) { $0.stop() }
        on(centre.skipForwardCommand) { $0.skip(forward: true) }
        on(centre.skipBackwardCommand) { $0.skip(forward: false) }
        // Where these are offered they take the place of next and previous.
        for command in [centre.skipForwardCommand, centre.skipBackwardCommand] { command.isEnabled = false }
        centre.changeShuffleModeCommand.addTarget { event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let on = event.shuffleType != .off
            DispatchQueue.main.async { if Player.shared.queue.isShuffling != on { Player.shared.toggleShuffle() } }
            return .success
        }
        centre.changeRepeatModeCommand.addTarget { event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode = event.repeatType == .one ? .one : event.repeatType == .all ? .all : .off
            DispatchQueue.main.async { Player.shared.setRepeat(mode) }
            return .success
        }
        centre.changePlaybackPositionCommand.addTarget { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int64(event.positionTime * 1000)
            DispatchQueue.main.async { Player.shared.seek(to: ms) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let now else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: now.title, MPMediaItemPropertyArtist: now.artist, MPMediaItemPropertyAlbumTitle: now.album,
            MPMediaItemPropertyPlaybackDuration: Double(duration) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(position) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0,
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = Self.mediaArtwork(artwork) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    /// The system asks for the picture on a thread of its own.
    private nonisolated static func mediaArtwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
