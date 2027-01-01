import Foundation

/// What the songs are called that a queue or list has from a streaming service. The library knows only its own,
/// and has nothing but the number of any other.
final class SongNames: @unchecked Sendable {
    static let shared = SongNames()
    struct Details: Decodable, Equatable { var title, artist, album: String; var artworkUrl: String?; var duration: Int64 }

    private let lock = NSLock()
    private var known: [String: Details] = [:]
    /// Those that were looked for, whether or not anything was found.
    private var asked: Set<String> = []
    private var waiting: [String] = []

    /// The same rows, with a name for each that has one. What nobody knows yet is looked up, and the queue told.
    func fill(_ rows: [Entry]) -> [Entry] {
        // A row without a date is not in the library.
        guard rows.contains(where: Self.isNameless) else { return rows }
        var missing: [String] = []
        let filled = rows.map { row -> Entry in
            guard Self.isNameless(row), let path = row.paths.first else { return row }
            guard let details = details(of: path) else {
                missing.append(path)
                return row
            }
            var row = row
            (row.title, row.artist, row.album, row.durationMs) = (details.title, details.artist, details.album, details.duration)
            row.artworkUrl = details.artworkUrl ?? row.artworkUrl
            return row
        }
        if !missing.isEmpty { look(for: missing) }
        return filled
    }

    private static func isNameless(_ row: Entry) -> Bool {
        guard row.modifiedMs == 0, let path = row.paths.first else { return false }
        return path.contains(":") && !path.hasPrefix("/") && (row.source ?? 0) & 1 == 0
    }

    func details(of path: String) -> Details? {
        if let kept = lock.withLock({ known[path] }) { return kept }
        guard Streaming.isOn, let found = Streaming.shared.call(Details.self, "trackDetails", ["path": path]), !found.title.isEmpty else { return nil }
        lock.withLock { known[path] = found }
        return found
    }

    private func look(for paths: [String]) {
        guard Streaming.isOn, Streaming.isOnline else { return }
        let isFirst = lock.withLock { () -> Bool in
            let new = paths.filter { asked.insert($0).inserted }
            defer { waiting += new }
            return waiting.isEmpty && !new.isEmpty
        }
        guard isFirst else { return }
        Task.detached(priority: .utility) { [self] in
            // Several lists ask at about the same time.
            try? await Task.sleep(for: .milliseconds(120))
            let paths = lock.withLock { () -> [String] in defer { waiting = [] }; return waiting }
            let found = await find(paths)
            guard !found.isEmpty else { return }
            Streaming.shared.call("noteSongs", ["songs": found.map { path, song in
                ["path": path, "title": song.title, "artist": song.artist, "album": song.album, "artworkUrl": song.artworkUrl ?? NSNull(), "durationMs": song.duration] as JSON
            }])
            await MainActor.run { Player.shared.namesChanged() }
        }
    }

    /// Looks them up at their services.
    func find(_ paths: [String]) async -> [String: Details] {
        async let apple = appleSongs(paths)
        async let spotify = spotifySongs(paths)
        let found = await apple.merging(await spotify) { $1 }
        lock.withLock { known.merge(found) { $1 } }
        return found
    }

    /// Apple's public catalogue has many songs for one question.
    private func appleSongs(_ paths: [String]) async -> [String: Details] {
        let prefix = AppleMusicPlayer.songPrefix
        let ids = paths.filter { $0.lowercased().hasPrefix(prefix) }.map { ($0, String($0.dropFirst(prefix.count))) }.filter { !$0.1.isEmpty && $0.1.allSatisfy(\.isNumber) }
        var found: [String: Details] = [:]
        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = ids[start..<min(start + 100, ids.count)]
            guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(part.map(\.1).joined(separator: ","))&country=\(await ExploreSource.country)"),
                  let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15)) else { continue }
            let songs = Self.read(data)
            for (path, id) in part { found[path] = songs[id] }
        }
        return found
    }

    /// The songs of an answer, by their id.
    static func read(_ data: Data) -> [String: Details] {
        struct Answer: Decodable { var results: [Song] }
        struct Song: Decodable { var trackId: Int?; var trackName, artistName, collectionName, artworkUrl100: String?; var trackTimeMillis: Int64? }
        var songs: [String: Details] = [:]
        for song in (try? JSONDecoder().decode(Answer.self, from: data))?.results ?? [] {
            guard let id = song.trackId, let title = song.trackName else { continue }
            songs[String(id)] = Details(title: title, artist: song.artistName ?? "", album: song.collectionName ?? "",
                                        artworkUrl: song.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "600x600bb"), duration: song.trackTimeMillis ?? 0)
        }
        return songs
    }

    private func spotifySongs(_ paths: [String]) async -> [String: Details] {
        var found: [String: Details] = [:]
        for path in paths.filter({ $0.lowercased().hasPrefix("spotify:track:") }).prefix(100) {
            if let one = await Streaming.shared.ask(Details.self, "spotify.details", ["path": path]), !one.title.isEmpty { found[path] = one }
        }
        return found
    }
}
