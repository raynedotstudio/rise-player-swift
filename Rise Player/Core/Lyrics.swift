import Foundation

struct LyricsSheet: Decodable {
    struct Word: Decodable {
        var text: String
        var startMs: Double
        var endMs: Double
        var endsWord: Bool
    }

    struct Row: Decodable {
        var kind: String
        var text: String
        var startMs: Int64
        var endMs: Int64
        var isTimed: Bool
        var words: [Word]
    }

    struct Credit: Decodable {
        var sourceName: String
        var sourceUrl: String?
        var submitter: String?
    }

    var rows: [Row]
    var text: String
    var isTimed: Bool
    var credit: Credit
    /// What may be written into the song's file; empty when nothing may.
    var syncedText: String

    /// As a file of lyrics has them.
    var lrc: String {
        guard isTimed, syncedText.isEmpty else { return isTimed ? syncedText : text }
        return rows.map { row in
            let time = String(format: "[%02d:%02d.%02d]", row.startMs / 60000, row.startMs / 1000 % 60, row.startMs / 10 % 100)
            return time + (row.kind == "interlude" ? "" : row.text)
        }.joined(separator: "\n")
    }
}

/// Who made a song.
struct SongCredits: Decodable {
    struct Person: Decodable { var name: String; var roles: [String] }

    var performers: [Person]
    var writers: [Person]
    var production: [Person]
    var fromMusicBrainz: Bool

    var isEmpty: Bool { performers.isEmpty && writers.isEmpty && production.isEmpty }
}

/// Follows the song, so that the panel can ask which line is sung at every frame.
final class LyricsClock {
    private var handle: OpaquePointer?

    init() { _ = rise_lyrics_clock_open(&handle) }
    deinit { rise_lyrics_clock_close(handle) }

    func sample(_ ms: Int64, playing: Bool) { if let handle { _ = rise_lyrics_clock_sample(handle, Double(ms), playing) } }
    func jump(_ ms: Int64) { if let handle { _ = rise_lyrics_clock_jump(handle, Double(ms)) } }
    func lines(_ starts: [Int64]) { if let handle { _ = rise_lyrics_clock_lines(handle, starts, starts.count) } }
    func now(offset: Double) -> RiseLyricsNow { rise_lyrics_clock_now(handle, offset) }
}

/// Finds the lyrics of a song: its own first, then what the listener's chosen services have.
final class LyricsFinder: Sendable {
    static let shared = LyricsFinder()
    private init() {}

    func ask(_ method: String, _ args: JSON) async -> Data? { try? await Streaming.shared.ask(method, args) }

    /// The core calls its file settings.json too, so in the app's own folder each would write over the other.
    private static let folder: String = {
        let made = Folders.state + "/Lyrics"
        try? FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
        return made
    }()

    static var settings: JSON {
        (try? Core.call("lyrics.settings", ["folder": folder])).flatMap(Core.object) as? JSON ?? [:]
    }

    /// What they are until the listener changes them: those of a folder that has none.
    static let usual = (try? Core.call("lyrics.settings", ["folder": "/var/empty"])).flatMap(Core.object) as? JSON ?? [:]

    static func change(_ changes: JSON) {
        _ = try? Core.call("lyrics.changeSettings", ["folder": folder, "changes": changes])
        NotificationCenter.default.post(name: .settingChanged, object: "Lyrics")
    }

    static func reset() {
        _ = try? Core.call("lyrics.changeSettings", ["folder": folder, "changes": NSNull()])
        NotificationCenter.default.post(name: .settingChanged, object: "Lyrics")
    }

    private struct Own: Decodable { var looksFurther: Bool; var sheet: LyricsSheet }

    enum Service: String, CaseIterable {
        case unison, lrcmux, lrclib

        var title: String { ["unison": "Unison", "lrcmux": "lrcmux", "lrclib": "LRCLIB"][rawValue]! }
    }

    /// What one service has, whether or not the listener has it asked by itself.
    func find(_ song: JSON, from service: Service) async -> LyricsSheet? {
        let found = await ask("lyrics.online", ["song": song, "services": [service.rawValue]])
        let sheet = found.flatMap { try? Core.decode(LyricsSheet?.self, $0) }
        return sheet?.rows.isEmpty == false ? sheet : nil
    }

    func credits(_ song: JSON, online: Bool) async -> SongCredits? {
        await ask("lyrics.credits", ["song": song, "online": online]).flatMap { try? Core.decode(SongCredits.self, $0) }
    }

    func find(path: String, title: String, artist: String, album: String, seconds: Int) async -> LyricsSheet? {
        let settings = Self.settings
        let own = await Task.detached {
            try? Core.decode(Own.self, Core.call("lyrics.own", ["path": path, "title": title, "settings": settings]))
        }.value
        let sheet = own?.sheet.rows.isEmpty == false ? own?.sheet : nil
        guard own?.looksFurther ?? true, !artist.isEmpty else { return sheet }
        let song: JSON = ["path": path, "title": title, "artist": artist, "album": album, "seconds": seconds]
        let online = await Streaming.shared.ask(LyricsSheet.self, "lyrics.find", ["song": song, "settings": settings])
        return online?.rows.isEmpty == false ? online : sheet
    }
}
