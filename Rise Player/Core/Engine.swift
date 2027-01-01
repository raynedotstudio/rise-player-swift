import AppKit

struct Track: Decodable {
    var kind: String
    var id: Int
    var title: String
    var language: String
    var codec: String
    var selected: Bool
    var secondary: Bool
    /// Subtitles that are drawn rather than written, as those of discs are.
    var isPicture: Bool?

    var name: String {
        let spoken = language.isEmpty ? nil : Locale.current.localizedString(forLanguageCode: language) ?? language
        let parts = [spoken, title.isEmpty ? nil : title].compactMap { $0 }
        return parts.isEmpty ? "Track \(id)" : parts.joined(separator: " · ")
    }
}

struct Opened: Decodable {
    struct Metadata: Decodable { var title: String; var mediaTitle: String; var artist: String; var album: String }
    struct Features: Decodable { var audio: Int; var video: Int; var subtitles: Int; var chapters: Int; var seekable: Bool }

    var path: String
    var title: String
    var isVideo: Bool
    var features: Features
    var metadata: Metadata
}

struct Readings: Decodable {
    var subtitle: String
    var secondSubtitle: String
    var muted: Bool
    var speed: Double?
    var keepsPitch: Bool?
}

struct AudioDevice: Decodable { var name: String; var description: String }

enum PlayerEvent {
    case completed, advanced(String), failed(String, String), size(Double, Double)
}

/// libmpv, as the core plays with it. Its handle may be used from any thread.
final class Engine: @unchecked Sendable {
    let handle: OpaquePointer
    var happened: ((PlayerEvent) -> Void)?

    /// The app's own copy, which the build puts there with all it needs.
    static var libraryPath: String? {
        guard let path = Bundle.main.privateFrameworksPath.map({ $0 + "/libmpv.2.dylib" }) else { return nil }
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// Reads libmpv and all it needs from the disk, which takes a moment, before anybody waits for it.
    static func warmUp() {
        guard let library = libraryPath else { return }
        DispatchQueue.global(qos: .utility).async { dlopen(library, RTLD_NOW) }
    }

    @MainActor init() throws {
        guard let library = Self.libraryPath else {
            throw CoreError(status: 2, message: "A part of Rise Player is missing. Install the app again.")
        }
        // mpv reads numbers with a point, whatever the listener's language writes.
        setlocale(LC_NUMERIC, "C")
        let settings = Settings.shared
        let options = Self.options
        let start: JSON = ["options": options, "loudnessLog": Folders.state + "/loudness.log",
                           "volume": settings.int("Player.Volume"), "volumeBoost": settings.int("Player.Volume.BoostPercent"),
                           "crossfadeSeconds": Self.crossfade, "smartVolume": settings.bool("Player.SmartVolume"),
                           "plugins": Plugins.folder]
        var out: OpaquePointer?
        let context = Context()
        try Core.check(rise_player_open(library, Core.text(start), { context, event in
            guard let context, let event else { return }
            let data = Data(bytes: event, count: strlen(event))
            Unmanaged<Context>.fromOpaque(context).takeUnretainedValue().tell(data)
        }, Unmanaged.passRetained(context).toOpaque(), &out))
        handle = out!
        context.engine = self
        _ = try? Core.call("mpv.useLibrary", ["path": library])
    }

    /// mpv's options that follow from the settings.
    @MainActor static var options: JSON {
        let settings = Settings.shared
        let screen = NSScreen.main?.frame.size ?? .zero, scale = NSScreen.main?.backingScaleFactor ?? 1
        var choices: JSON = ["quality": settings.string("Player.Stream.Quality"), "cacheFolder": Folders.cache,
                             "screenWidth": Int(screen.width * scale), "screenHeight": Int(screen.height * scale),
                             "audioDevice": AirPlay.shared.isOn ? AirPlay.engineName : settings.string("Player.AudioDevice"), // Some radio servers turn away a browser that says no more of itself.
                             "userAgent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) RisePlayer/1.0"]
        if settings.bool("Player.Stream.BrowserCookies") { choices["cookiesFrom"] = browser }
        return (try? Core.call("playback.options", ["choices": choices])).flatMap(Core.object) as? JSON ?? [:]
    }

    /// The listener's browser as yt-dlp names it, for the sign-ins it may use.
    static var browser: String {
        let app = URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        let id = app.flatMap { Bundle(url: $0)?.bundleIdentifier }?.lowercased() ?? ""
        return ["chrome", "firefox", "edge", "brave", "vivaldi", "opera", "chromium"].first(where: id.contains) ?? "safari"
    }

    static var crossfade: Int {
        let settings = Settings.shared
        return settings.bool("Player.Crossfade.Enabled") ? settings.int("Player.Crossfade.Seconds") : 0
    }

    /// Lives as long as the program, as the player may call it from any thread until it is shut down.
    private final class Context {
        weak var engine: Engine?

        func tell(_ data: Data) {
            guard let told = Core.object(data) as? JSON else { return }
            let text = { (key: String) in told[key] as? String ?? "" }
            let event: PlayerEvent
            switch text("event") {
            case "completed": event = .completed
            case "advanced": event = .advanced(text("path"))
            case "failed": event = .failed(text("path"), text("message"))
            case "videoSize": event = .size((told["width"] as? NSNumber)?.doubleValue ?? 0, (told["height"] as? NSNumber)?.doubleValue ?? 0)
            default: return
            }
            DispatchQueue.main.async { [weak self] in self?.engine?.happened?(event) }
        }
    }

    private let loading = DispatchQueue(label: "studio.rayne.rise.loading", qos: .userInitiated)
    private let turns = NSLock()
    private var asked = 0

    /// A place in line for `load`, taken the moment something is asked for, as looking a stream up takes a while.
    /// Whatever has an earlier one is no longer opened.
    @discardableResult
    func ask() -> Int { turns.withLock { asked += 1; return asked } }

    /// Opens an item, and ends once it plays. Something asked for later takes its place.
    func load(_ path: String, turn: Int, at position: Int64, languages: (audio: String, subtitles: String), extra: JSON = [:]) async throws -> Opened {
        var request: JSON = extra.merging(["path": path, "positionMs": position]) { a, _ in a }
        if Core.source(of: path).disc { request["discMenu"] = Settings.shared.string("Player.DiscStart") == "Menu" }
        if !languages.audio.isEmpty { request["audioLanguages"] = languages.audio }
        if !languages.subtitles.isEmpty { request["subtitleLanguages"] = languages.subtitles }
        return try await withCheckedThrowingContinuation { answer in
            // One after the other, or an earlier one could come in last and play in the place of the one that was asked for.
            loading.async { [self] in
                answer.resume(with: Result {
                    guard turns.withLock({ asked }) == turn else { throw CoreError(status: 9, message: "") }
                    return try Core.decode(Opened.self, Core.data { rise_player_load(handle, Core.text(request), $0) })
                })
            }
        }
    }

    var state: RisePlayerState {
        var state = RisePlayerState()
        _ = rise_player_state(handle, &state)
        return state
    }

    @discardableResult
    func call(_ method: String, _ args: JSON = [:]) -> Any? { raw(method, args).flatMap(Core.object) }

    /// The same for one whose failure is to be told.
    func demand(_ method: String, _ args: JSON = [:]) throws { _ = try Core.data { rise_player_call(handle, method, Core.text(args), $0) } }

    private func raw(_ method: String, _ args: JSON) -> Data? {
        try? Core.data { rise_player_call(handle, method, Core.text(args), $0) }
    }

    var tracks: [Track] { raw("tracks", [:]).flatMap { try? Core.decode([Track].self, $0) } ?? [] }
    /// mpv has two ways to the same speakers, and says so. One of them is enough to choose from.
    var devices: [AudioDevice] {
        let all = raw("audioDevices", [:]).flatMap { try? Core.decode([AudioDevice].self, $0) } ?? []
        return all.filter { !$0.name.hasPrefix("avfoundation") }
    }

    func readings(video: Bool) -> Readings? {
        raw("readings", ["isVideo": video]).flatMap { try? Core.decode(Readings.self, $0) }
    }

    func shutDown() { _ = rise_player_shut_down(handle) }
}
