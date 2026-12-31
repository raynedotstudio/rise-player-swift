import Foundation

struct Playlist: Codable, Hashable {
    var name: String
    var filePath: String
    var coverPath: String?
    var description: String?

    var json: JSON {
        ["name": name, "filePath": filePath, "coverPath": coverPath ?? NSNull(), "description": description ?? NSNull()]
    }
}

struct PlaylistSummary: Decodable {
    var playlist: Playlist
    var trackCount: Int
    var durationMs: Int64
}

/// The listener's playlists. Their files and the list of them are the core's business.
enum Playlists {
    @discardableResult
    private static func call(_ method: String, _ args: JSON = [:]) throws -> Data {
        try Core.data {
            rise_playlists_call(Settings.shared.handle, Library.shared.handle, Folders.playlists, method, Core.text(args), $0)
        }
    }

    private static func changing(_ method: String, _ args: JSON) throws {
        try call(method, args)
        told()
    }

    private static func told() { NotificationCenter.default.post(name: .playlistsChanged, object: nil) }

    static func summaries() -> [PlaylistSummary] {
        (try? Core.decode([PlaylistSummary].self, call("summaries"))) ?? []
    }

    static func all() -> [Playlist] { (try? Core.decode([Playlist].self, call("all"))) ?? [] }

    static func entries(_ playlist: Playlist) -> [String] {
        (try? Core.decode([String].self, call("entries", ["playlist": playlist.json]))) ?? []
    }

    private static func songs(_ paths: [String]) -> [JSON] {
        let rows = Library.shared.current()?.rows(for: paths) ?? []
        // Without a library they are still worth keeping.
        guard rows.count == paths.count else { return paths.map { ["path": $0] } }
        return rows.enumerated().map { index, entry in
            // What is not in the library is known by what its service said of it.
            let details = entry.artist.isEmpty && Streaming.shared.isOpen && Core.source(of: paths[index]).isOnline
                ? Streaming.shared.call(OnlinePlayback.Details.self, "openingDetails", ["path": paths[index]]) : nil
            return ["path": paths[index], "title": details?.title ?? entry.title, "artist": details?.artist ?? entry.artist, "album": details?.album ?? entry.album,
                    "artworkUrl": entry.artworkUrl ?? NSNull(), "durationMs": details?.duration ?? entry.durationMs]
        }
    }

    /// Keeps the songs liked on the services among the favourites.
    static func follow(liked: Any) {
        guard let data = try? call("followFavourites", ["liked": liked]), Core.object(data) as? Bool == true else { return }
        told()
    }

    static func create(_ name: String, description: String?, cover: String? = nil, paths: [String]) throws {
        let new: JSON = ["name": name, "description": description ?? NSNull(), "coverPath": cover ?? NSNull()]
        try changing("create", ["new": new, "songs": songs(paths)])
    }

    static func add(_ paths: [String], to playlist: Playlist) throws {
        try changing("append", ["playlist": playlist.json, "songs": songs(paths)])
    }

    static func rename(_ playlist: Playlist, to name: String) throws {
        try changing("rename", ["playlist": playlist.json, "name": name])
    }

    static func remove(_ playlist: Playlist) throws { try changing("remove", ["playlist": playlist.json]) }

    static func removeEntry(_ index: Int, of playlist: Playlist) throws {
        try changing("removeEntry", ["playlist": playlist.json, "index": index])
    }

    static func moveEntry(_ index: Int, by offset: Int, of playlist: Playlist) throws {
        try changing("moveEntry", ["playlist": playlist.json, "index": index, "offset": offset])
    }

    static func setCover(_ playlist: Playlist, _ picture: String?) throws {
        try changing("setCover", ["playlist": playlist.json, "picture": picture ?? NSNull()])
    }

    static func setDescription(_ playlist: Playlist, _ text: String?) throws {
        try changing("setDescription", ["playlist": playlist.json, "description": text ?? NSNull()])
    }

    static func importFile(_ path: String) throws { try changing("import", ["path": path]) }

    static func export(_ playlist: Playlist, to path: String) throws {
        try call("export", ["playlist": playlist.json, "path": path])
    }

    // MARK: Favourites

    /// The one playlist everybody has. It is made the first time something goes in it.
    static func favourites() -> Playlist? { all().first(where: isFavourites) }

    static func isFavourites(_ playlist: Playlist) -> Bool { (playlist.filePath as NSString).lastPathComponent == "Favourites.m3u8" }

    static let favouritesName = "Favourites"

    static func favouritePaths() -> [String] { (try? Core.decode([String].self, call("favouritePaths"))) ?? [] }

    static func addFavourites(_ paths: [String]) throws {
        try call("favourites", ["name": favouritesName])
        try changing("addFavourites", ["songs": songs(paths)])
    }

    static func removeFavourites(_ paths: [String]) throws { try changing("removeFavourites", ["paths": paths]) }

    /// Puts songs back where they were taken from.
    static func insert(_ songs: [(index: Int, path: String)], into playlist: Playlist) throws {
        // The core keeps every song once, so one that is there twice comes back once.
        let known = Set(entries(playlist))
        let songs = songs.filter { !known.contains($0.path) }
        try call("append", ["playlist": playlist.json, "songs": self.songs(songs.map(\.path))])
        let count = entries(playlist).count
        for (place, song) in songs.sorted(by: { $0.index < $1.index }).enumerated() {
            let from = count - songs.count + place
            if song.index != from { try call("moveEntry", ["playlist": playlist.json, "index": from, "offset": song.index - from]) }
        }
        told()
    }

    static func removeEntries(_ indexes: [Int], of playlist: Playlist) throws {
        defer { told() }
        for index in indexes.sorted(by: >) { try call("removeEntry", ["playlist": playlist.json, "index": index]) }
    }

    /// Gives the songs the order of `order`, whose numbers are the places they have now.
    static func arrange(_ order: [Int], of playlist: Playlist) throws {
        defer { told() }
        var now = Array(order.indices)
        for (place, wanted) in order.enumerated() {
            guard let from = now[place...].firstIndex(of: wanted), from != place else { continue }
            try call("moveEntry", ["playlist": playlist.json, "index": from, "offset": place - from])
            now.insert(now.remove(at: from), at: place)
        }
    }
}
