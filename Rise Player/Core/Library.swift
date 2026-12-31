import Foundation

/// A song, album, artist or video, as the core's catalog has it.
struct Entry: Decodable, Hashable {
    var title: String
    var album: String
    var artist: String
    var genre: String
    var year: Int
    var trackNumber: Int
    var trackCount: Int
    var createdMs: Int64
    var modifiedMs: Int64
    var durationMs: Int64
    var rating: Double?
    var fileName: String
    var paths: [String]
    var isVideo: Bool
    /// Its copies in other places, such as a service it is also on.
    var elsewhere: [String]?
    /// The picture a service has for it.
    var artworkUrl: String?
    /// Where it is, in the core's bits: 1 this Mac, 2 Apple Music, 4 Spotify, 8 the internet.
    var source: Int?
    var inLibrary: Bool?
    /// Which section it was read from. An artist looks like one of their albums otherwise.
    var section: Section?

    var isAlbum: Bool { section == .albums }
    var isPerson: Bool { section == .artists }

    /// The file or address of its cover.
    var art: String? { isLocal ? paths.first : artworkUrl ?? paths.first }
    var isLocal: Bool { source.map { $0 & 1 != 0 } ?? !(paths.first ?? "").contains("://") }
}

enum Section: String, Codable { case songs, albums, artists, videos }

/// Which of a section's entries are wanted. Nothing set is all of them.
struct Scope: Equatable {
    var artist: String?
    var paths: [String]?
    /// `local`, `appleMusic` or `spotify`.
    var source: String?
    var filter = Filter()

    struct Filter: Equatable {
        /// Only these files, such as the favourites.
        var among: [String]?
        var genre: String?
        var decade: Int?
        var addedDays: Int?
        var minRating: Int?
        /// In minutes, from the first up to the second.
        var from: Int?
        var to: Int?

        var json: JSON {
            var filter: JSON = [:]
            filter["among"] = among
            filter["genre"] = genre
            filter["decade"] = decade
            filter["addedSinceMs"] = addedDays.map { Int64(Date().timeIntervalSince1970 * 1000) - Int64($0) * 86_400_000 }
            filter["minRating"] = minRating
            filter["minLengthMs"] = from.map { $0 * 60_000 }
            filter["maxLengthMs"] = to.map { $0 * 60_000 }
            return filter
        }
    }

    fileprivate var json: JSON {
        var scope: JSON = [:]
        scope["artist"] = artist
        scope["paths"] = paths
        scope["source"] = source
        let filter = filter.json
        if !filter.isEmpty { scope["filter"] = filter }
        return scope
    }
}

struct Sort: Equatable {
    var by: String
    var descending = false
}

/// The media index and the catalog made from it. Reading may be done on any thread.
final class Library: @unchecked Sendable {
    static let shared = Library()
    let handle: OpaquePointer
    private let work = DispatchQueue(label: "studio.rayne.rise.library", qos: .userInitiated)
    private let lock = NSLock()
    /// Held while a catalog is made, which takes a moment, so that nobody waits who only wants the one there is.
    private let making = NSLock()
    private var catalog: Catalog?
    /// The one before, for whoever cannot wait for the next.
    private var last: Catalog?
    /// Goes up whenever the library is different.
    private var version = 0
    private var sources: [(source: String, title: String)] = []
    /// The streaming services with songs in the library, as the core and the listener call them.
    var services: [(source: String, title: String)] { lock.withLock { sources } }
    private(set) var isScanning = false

    private init() {
        Folders.make()
        var out: OpaquePointer?
        let file = Folders.state + "/library.db"
        if rise_library_open(file, &out) != 0 {
            // Damaged, most likely. It is only an index of the listener's files, so a new one is made, and the old one kept beside it.
            for part in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: file + ".bad" + part)
                try? FileManager.default.moveItem(atPath: file + part, toPath: file + ".bad" + part)
            }
            if rise_library_open(file, &out) != 0 { _ = rise_library_open(Folders.spare() + "/library.db", &out) }
        }
        guard let out else { fatalError("The library cannot be opened") }
        handle = out
    }

    /// The core keeps folders in one setting. Null means that none was ever chosen.
    var folders: [String] { Settings.shared.strings("Player.Library.Folders") }

    func start() {
        _ = rise_library_listen_to(handle, { _, event, _ in
            DispatchQueue.main.async {
                let library = Library.shared
                switch event {
                case 0: library.isScanning = true
                case 2: library.forget()
                case 3, 4: library.isScanning = false
                default: return
                }
                NotificationCenter.default.post(name: .libraryChanged, object: nil)
            }
        }, nil)
        scan()
    }

    func add(_ urls: [URL]) {
        Settings.shared.change(list: "Player.Library.Folders", urls.map(\.path), add: true)
        scan()
    }

    func remove(_ folder: String) {
        Settings.shared.change(list: "Player.Library.Folders", [folder], add: false)
        scan()
    }

    func scan() {
        let request = Core.text(["folders": folders])
        work.async { [self] in
            _ = try? Core.data { rise_library_scan(handle, request, $0) }
            _ = rise_library_watch(handle, request)
        }
    }

    func hide(_ paths: [String]) {
        Settings.shared.change(list: "Library.HiddenPaths", paths, add: true)
        refresh()
    }

    func unhide(_ paths: [String]) {
        Settings.shared.change(list: "Library.HiddenPaths", paths, add: false)
        refresh()
    }

    /// The songs of the streaming services are different now.
    func servicesChanged() { refresh() }

    /// Has every page read the library anew.
    func refresh() {
        forget()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .libraryChanged, object: nil) }
    }

    private func forget() { lock.withLock { catalog = nil; version += 1 } }

    /// The catalog of the library as it is now.
    func current() -> Catalog? {
        if let made = lock.withLock({ catalog }) { return made }
        return making.withLock {
            let (made, now) = lock.withLock { (catalog, version) }
            if let made { return made }
            let new = Catalog(library: handle, hidden: Settings.shared.strings("Library.HiddenPaths"))
            let found = [("appleMusic", "Apple Music"), ("spotify", "Spotify")].filter { source, _ in
                new?.entries(.songs, sort: nil, scope: Scope(source: source)).isEmpty == false
            }
            lock.withLock {
                sources = found
                last = new
                if version == now { catalog = new }
            }
            return new
        }
    }

    /// The catalog as it was a moment ago, for what must not hold up the window.
    func recent() -> Catalog? { lock.withLock { catalog ?? last } ?? current() }

    /// Asks the catalog something without holding up the window.
    func ask<T>(_ question: @escaping (Catalog) -> T) async -> T? {
        await withCheckedContinuation { answer in
            DispatchQueue.global(qos: .userInitiated).async { answer.resume(returning: self.current().map(question)) }
        }
    }
}

final class Catalog: @unchecked Sendable {
    let handle: OpaquePointer

    fileprivate init?(library: OpaquePointer, hidden: [String]) {
        var out: OpaquePointer?
        guard rise_hub_catalog_open(library, Core.text(hidden), Streaming.shared.openHandle, &out) == 0, let out else { return nil }
        handle = out
    }

    deinit { rise_hub_catalog_close(handle) }

    private func entries(_ call: (UnsafeMutablePointer<RiseBuffer>) -> Int32) -> [Entry] {
        (try? Core.decode([Entry].self, Core.data(call))) ?? []
    }

    private func marked(_ entries: [Entry], _ section: Section) -> [Entry] {
        var entries = entries
        for place in entries.indices { entries[place].section = section }
        return entries
    }

    func entries(_ section: Section, sort: Sort? = nil, artist: String? = nil, paths: [String]? = nil) -> [Entry] {
        entries(section, sort: sort, scope: Scope(artist: artist, paths: paths))
    }

    func entries(_ section: Section, sort: Sort?, scope: Scope) -> [Entry] {
        var request: JSON = ["kind": section.rawValue]
        if let sort {
            request["sort"] = sort.by
            request["descending"] = sort.descending
        }
        let scope = scope.json
        if !scope.isEmpty { request["scope"] = scope }
        return marked(entries { rise_hub_catalog_entries(handle, Core.text(request), $0) }, section)
    }

    /// All songs and videos.
    var count: Int { entries(.songs).count + entries(.videos).count }

    func rows(for paths: [String]) -> [Entry] {
        SongNames.shared.fill(Outside.shared.fill(entries { rise_hub_catalog_rows_for_paths(handle, Core.text(paths), $0) }))
    }

    private func ask(_ method: String, _ args: JSON) -> Data {
        (try? Core.data { rise_hub_catalog_call(handle, method, Core.text(args), $0) }) ?? Data()
    }

    func album(of path: String, title: String, artist: String) -> Entry? {
        ((try? Core.decode(Entry?.self, ask("findAlbum", ["songs": [path], "title": title, "artist": artist]))) ?? nil).flatMap { marked([$0], .albums).first }
    }

    /// The songs of an album, in its order.
    func songs(ofAlbum paths: [String]) -> [Entry] {
        (try? Core.decode([Entry].self, ask("albumSongs", ["songs": paths]))) ?? rows(for: paths)
    }

    /// The album some songs are on once their tags were changed.
    func album(afterEditing paths: [String], title: String) -> Entry? {
        ((try? Core.decode(Entry?.self, ask("albumAfterEdit", ["songs": paths, "title": title]))) ?? nil).flatMap { marked([$0], .albums).first }
    }

    /// The artist of the library somebody means, however they write the name.
    func person(_ name: String) -> Entry? {
        guard let known = try? Core.decode(String?.self, ask("person", ["name": name])) else { return nil }
        return entries(.artists, artist: known).first { $0.title == known } ?? entries(.artists).first { $0.title == known }
    }

    /// Who else is on an album.
    func guests(on songs: [Entry], by artist: String) -> [String] {
        (try? Core.decode([String].self, ask("featuredOn", ["albumArtist": artist, "titles": songs.map(\.title), "credits": songs.map(\.artist)]))) ?? []
    }

    /// Everybody these songs name, the most credited first.
    func artists(in songs: [Entry]) -> [String] {
        (try? Core.decode([String].self, Core.data { rise_hub_catalog_artists_in(handle, Core.text(songs.map(\.artist)), $0) })) ?? []
    }

    struct Choices: Decodable, Equatable { var genres: [String]; var decades: [Int]; var hasRatings: Bool }

    func choices(_ section: Section) -> Choices {
        (try? Core.decode(Choices.self, ask("filterChoices", ["kind": section.rawValue]))) ?? Choices(genres: [], decades: [], hasRatings: false)
    }

    struct Start: Decodable {
        struct Genre: Decodable { var name: String; var songCount: Int; var sample: Entry }
        var genres: [Genre]
        var added: [Entry]
        var artists: [Entry]
        var albums: [Entry]
    }

    /// What there is to look at before anything is searched for. It is something else every day.
    func start(recent: [String]) -> Start? {
        let day = Int(Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())) / 86_400
        guard var start = try? Core.decode(Start.self, ask("searchStart", ["request": ["recent": recent, "day": day]])) else { return nil }
        start.added = marked(start.added, .albums)
        start.albums = marked(start.albums, .albums)
        start.artists = marked(start.artists, .artists)
        return start
    }

    /// The kinds that have anything for a search.
    func kinds(for query: String) -> [String] {
        (try? Core.decode([String].self, Core.data { rise_hub_catalog_available_filters(handle, query, $0) })) ?? []
    }

    private let lyricsLock = NSLock()
    private var hasLyrics = false

    /// Reads the lyrics kept next to songs, so that a search finds words in them. Says whether it did now.
    func readLyrics() -> Bool {
        lyricsLock.lock()
        defer { lyricsLock.unlock() }
        guard !hasLyrics else { return false }
        hasLyrics = true
        return (try? Core.data { rise_hub_catalog_index_sidecar_lyrics(handle, $0) }) != nil
    }

    func artists(of entry: Entry) -> [String] {
        (try? Core.decode([String].self, ask("artistsOf", ["title": entry.title, "credit": entry.artist]))) ?? []
    }

    struct Related: Decodable { var name: String; var paths: [String] }

    /// `similar` are the names somebody who knows says are alike.
    func related(to artist: String, genre: String?, similar: [String] = []) -> [Related] {
        var args: JSON = ["artist": artist, "similar": similar]
        args["genre"] = genre ?? NSNull()
        return (try? Core.decode([Related].self, ask("relatedArtists", args))) ?? []
    }

    struct Found: Decodable { var kind: String; var entries: [Int] }

    /// What matches, best first. The positions the core gives are those of a section without a sort.
    func search(_ query: String, filter: String, sort: Sort? = nil) -> [(Section, [Entry])] {
        var asked: JSON = ["query": query, "filter": filter]
        if let sort {
            asked["sort"] = sort.by
            asked["descending"] = sort.descending
        }
        let request = Core.text(asked)
        guard let found = try? Core.decode([Found].self, Core.data { rise_hub_catalog_search(handle, request, $0) })
        else { return [] }
        return found.compactMap { part in
            guard let section = Section(rawValue: part.kind) else { return nil }
            let all = entries(section)
            let hits = part.entries.compactMap { all.indices.contains($0) ? all[$0] : nil }
            return hits.isEmpty ? nil : (section, hits)
        }
    }
}
