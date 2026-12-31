import Foundation
import os

extension Notification.Name {
    /// Somebody signed in to a service, or out of it.
    static let sessionChanged = Notification.Name("RiseSessionChanged")
    /// How far the services' libraries are read.
    static let readingChanged = Notification.Name("RiseReadingChanged")
}

enum Service: String, Codable, CaseIterable {
    case appleMusic, spotify

    var name: String { self == .appleMusic ? "Apple Music" : "Spotify" }
    var symbol: String { self == .appleMusic ? "music.note" : "dot.radiowaves.left.and.right" }
    /// As the settings have it.
    var setting: String { self == .appleMusic ? "AppleMusic" : "Spotify" }
    var number: Int32 { self == .appleMusic ? 0 : 1 }
    /// The bit of `media.placeOf`.
    var place: Int { self == .appleMusic ? 2 : 4 }

    init?(setting: String) {
        guard let found = Self.allCases.first(where: { $0.setting == setting }) else { return nil }
        self = found
    }

    /// The service a queue path or link is from.
    init?(path: String) {
        guard path.contains(":"), !path.hasPrefix("/") else { return nil }
        let place = (try? Core.call("media.placeOf", ["path": path])).flatMap(Core.object) as? Int
        guard let found = Self.allCases.first(where: { $0.place == place }) else { return nil }
        self = found
    }
}

/// Something of a service's catalogue.
struct OnlineItem: Codable, Hashable {
    enum Kind: String, Codable { case album, playlist, artist, track, station, musicVideo, concert }

    var id: String
    var title: String
    var subtitle: String
    var artworkUrl: String?
    var externalUrl: String?
    var previewUrl: String?
    var duration: Int64
    var trackCount: Int
    var year: Int
    var kind: Kind
    var provider: Service
    var album: String

    /// As the core asks for songs to play.
    var track: OnlineTrack {
        let plays = kind == .track && !id.isEmpty
        return OnlineTrack(title: title, artist: subtitle, album: album, artworkUrl: artworkUrl, previewUrl: previewUrl, duration: duration,
                           trackId: id, appleMusicId: plays && provider == .appleMusic ? id : nil,
                           spotifyId: plays && provider == .spotify ? id : nil, isVideo: kind == .musicVideo)
    }
}

struct OnlineTrack: Codable, Hashable {
    var title = ""
    var artist = ""
    var album = ""
    var artworkUrl: String?
    var previewUrl: String?
    var duration: Int64 = 0
    var trackId: String?
    var appleMusicId: String?
    var spotifyId: String?
    var isVideo = false
    var libraryPath: String?
}

struct OnlineAlbum: Codable, Hashable {
    var id: String
    var title: String
    var artist: String
    var url: String
    var artworkUrl: String?
    var year: Int
    var trackCount: Int
    var isSingle: Bool
    var isClean: Bool
}

struct OnlineArtist: Codable, Hashable {
    var provider: Service
    var id: String
    var name: String
}

struct OnlineSection: Decodable {
    var title: String
    var subtitle: String?
    var layout: String
    var items: [OnlineItem]
    var cardSize: String
}

struct ReadingStatus: Decodable, Equatable {
    var provider: Service?
    var songCount: Int
    var isReading: Bool
    var readFailed: Bool
    var total: Int
}

/// The one client of the streaming services, which also finds lyrics. The core makes the requests, keeps the
/// sign-ins in the keychain and runs the services' own players. It is only opened once something needs it.
final class Streaming: @unchecked Sendable {
    static let shared = Streaming()
    /// What the core has to say about it, for Console. It names no songs and no accounts.
    private static let log = Logger(subsystem: "studio.rayne.rise.player", category: "streaming")

    private let lock = NSLock()
    private var opened: OpaquePointer?
    private var last: UInt64 = 0
    private var waiting: [UInt64: CheckedContinuation<Data, Error>] = [:]
    /// What the services' players say, on the main thread.
    var playerHappened: ((JSON) -> Void)?

    private init() {}

    /// Nothing is asked of the internet unless the listener is there to be reached.
    static var isOnline: Bool {
        #if DEBUG
        if pretendsOffline { return false }
        #endif
        return rise_is_online()
    }
    #if DEBUG
    /// For checks: as if there were no connection, and every question that is asked.
    static var pretendsOffline = false
    static var asked: ((String) -> Void)?
    static var logged: ((String) -> Void)?
    #endif
    static var isOn: Bool { Settings.shared.bool("Player.Stream.Enabled") }

    /// Whether somebody was signed in when the app was last used, which does not need the client.
    static var hasKeptSessions: Bool {
        ["bin", "json"].contains { FileManager.default.fileExists(atPath: Folders.state + "/streaming-sessions." + $0) }
    }

    var isOpen: Bool { lock.withLock { opened != nil } }
    /// The client if there is one, for the library to add its songs.
    var openHandle: OpaquePointer? { lock.withLock { opened } }

    private var handle: OpaquePointer? {
        lock.withLock {
            if opened == nil {
                let does = UInt32(RISE_CORE_NETWORK | RISE_CORE_SECRETS | RISE_CORE_BROWSER)
                let status = rise_client_open(Folders.state, Folders.cache, does, { _, event, id, text, textLength, data, length, _ in
                    let words = text.map { String(decoding: UnsafeBufferPointer(start: $0, count: textLength), as: UTF8.self) } ?? ""
                    Streaming.shared.heard(Int(event), id, words, data.map { Data(bytes: $0, count: length) } ?? Data())
                }, nil, &opened)
                if status != 0 { opened = nil }
                // Without this the core drops what Spotify's own player says, and setting it up never ends.
                if let opened {
                    _ = try? Core.data { rise_client_call(opened, "player.attach", Core.text(["provider": Service.spotify.rawValue, "isAttached": true]), $0) }
                }
            }
            return opened
        }
    }

    /// Comes on any thread.
    private func heard(_ event: Int, _ id: UInt64, _ text: String, _ data: Data) {
        switch event {
        case 8: answer(id, .success(data))
        case 9: answer(id, .failure(CoreError(status: 1, message: text)))
        case 10: answer(id, .failure(SignedOut(service: Core.object(Data(text.utf8)).flatMap { $0 as? String }.flatMap(Service.init(rawValue:)))))
        case 5: tell(.sessionChanged)
        case 6: Self.log.notice("\(text, privacy: .public)")
            #if DEBUG
            Self.logged?(text)
            #endif
        case 7: tell(.readingChanged)
        case 11: DispatchQueue.main.async { Library.shared.servicesChanged() }
        case 13:
            guard let event = Core.object(Data(text.utf8)) as? JSON else { return }
            DispatchQueue.main.async { self.playerHappened?(event) }
        default: break
        }
    }

    private func tell(_ name: Notification.Name) {
        DispatchQueue.main.async { NotificationCenter.default.post(name: name, object: nil) }
    }

    /// The service wants the listener to sign in again.
    struct SignedOut: LocalizedError {
        var service: Service?
        var errorDescription: String? { "Sign in to \(service?.name ?? "the service") again to go on." }
    }

    private func answer(_ id: UInt64, _ result: Result<Data, Error>) {
        lock.withLock { waiting.removeValue(forKey: id) }?.resume(with: result)
    }

    // MARK: Asking

    /// Asks what is known already, which needs no network.
    func data(_ method: String, _ args: JSON = [:]) -> Data? {
        guard let handle else { return nil }
        return try? Core.data { rise_client_call(handle, method, Core.text(args), $0) }
    }

    @discardableResult
    func call(_ method: String, _ args: JSON = [:]) -> Any? { data(method, args).flatMap(Core.object) }

    func call<T: Decodable>(_ type: T.Type, _ method: String, _ args: JSON = [:]) -> T? {
        data(method, args).flatMap { try? Core.decode(T?.self, $0) }
    }

    /// As `call`, for what may take a moment, without holding up the window.
    func later(_ method: String, _ args: JSON = [:]) {
        DispatchQueue.global(qos: .utility).async { _ = self.data(method, args) }
    }

    /// Asks the services. A task that is cancelled drops its question.
    func ask(_ method: String, _ args: JSON = [:], with library: Catalog?? = nil) async throws -> Data {
        guard let handle else { throw CoreError(status: 1, message: "The streaming services can’t be reached.") }
        #if DEBUG
        Self.asked?(method)
        #endif
        let id = lock.withLock { last += 1; return last }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (answer: CheckedContinuation<Data, Error>) in
                lock.withLock { waiting[id] = answer }
                let text = Core.text(args)
                let status = library.map { rise_client_ask_library(handle, id, $0?.handle, method, text) } ?? rise_client_start(handle, id, method, text)
                if status != 0 { self.answer(id, .failure(CoreError(status: Int32(status), message: "The question “\(method)” was refused."))) }
                // It was cancelled before there was anything to cancel.
                if Task.isCancelled { self.cancel(id) }
            }
        } onCancel: { self.cancel(id) }
    }

    private func cancel(_ id: UInt64) {
        if let opened = openHandle { _ = rise_client_cancel(opened, id) }
        answer(id, .failure(CancellationError()))
    }

    /// Asks, and reads the answer. Nil when there is none, whatever the reason.
    func ask<T: Decodable>(_ type: T.Type, _ method: String, _ args: JSON = [:], with library: Catalog?? = nil) async -> T? {
        guard let data = try? await ask(method, args, with: library) else { return nil }
        return try? Core.decode(T?.self, data)
    }

    /// Asks for a file, which is empty when there is none.
    func file(_ method: String, _ args: JSON) async -> Data? {
        guard let data = try? await ask(method, args), !data.isEmpty else { return nil }
        return data
    }

    // MARK: Who is signed in

    /// The services that are signed in to, the first one first. Opens no client when nobody ever was.
    var services: [Service] {
        guard isOpen || Self.hasKeptSessions else { return [] }
        return call([Service].self, "signedInProviders") ?? []
    }

    var status: ReadingStatus? { isOpen ? call(ReadingStatus.self, "libraryStatus") : nil }
    var statuses: [ReadingStatus] { isOpen ? call([ReadingStatus].self, "libraryStatuses") ?? [] : [] }

    /// Which service comes first, as the listener chose it. The core takes it from now on.
    func putFirst() {
        guard isOpen else { return }
        call("putFirst", ["provider": Service(setting: Settings.shared.string("Streaming.FirstService"))?.rawValue ?? NSNull()])
    }

    /// Adds the services' songs to the library, or takes them out again. The first time, this reads the ones that
    /// were kept, so it is done aside.
    func fuse() {
        let folder: Any = Settings.shared.bool("Library.Cache.AlbumArt") ? Self.pictures("albums") : NSNull()
        later("fuseLibrary", ["isOn": Self.isOn, "coverFolder": folder])
    }

    /// Where pictures of a kind are kept: `albums`, `artists` or `small`.
    static func pictures(_ kind: String) -> String { folders[kind] ?? Folders.cache + "/artwork" }

    private static let folders: [String: String] = {
        // A test keeps to its own folder.
        if ProcessInfo.processInfo.environment["RISE_DATA_DIR"] != nil {
            let albums = Folders.cache + "/artwork"
            return ["albums": albums, "artists": albums + "/artists", "small": albums + "/small"]
        }
        return (try? Core.call("pictures.folders")).flatMap(Core.object) as? [String: String] ?? [:]
    }()
}

/// yt-dlp, which plays YouTube's videos. The listener has their own copy; the core looks along the PATH, which an
/// app that was not started from a shell has next to nothing in.
enum YtDlp {
    static func lookInUsualPlaces() {
        let home = NSHomeDirectory()
        let usual = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", home + "/.local/bin", home + "/bin", "/usr/bin", "/bin"]
        var places = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        places += usual.filter { !places.contains($0) }
        setenv("PATH", places.joined(separator: ":"), 1)
    }

    /// The core remembers what it found first, so a copy that came later is looked for here.
    static var isInstalled: Bool {
        let places = String(cString: getenv("PATH")).split(separator: ":")
        return places.contains { FileManager.default.isExecutableFile(atPath: $0 + "/yt-dlp") }
    }
}
