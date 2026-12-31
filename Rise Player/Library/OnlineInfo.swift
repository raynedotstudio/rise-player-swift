import AppKit

/// What is known on the internet about artists and albums. The core fetches it through its streaming client, so
/// the streaming part says how; until it does, the pages show what the library has.
@MainActor
protocol OnlineInfoSource: AnyObject {
    /// The life of an artist, as the core's `artists.biography` text or plain words.
    func biography(of artist: String) async -> String?
    /// What is written about an album.
    func notes(on album: String, by artist: String) async -> String?
    /// A file with a picture of the artist, kept by the core.
    func picture(of artist: String) async -> String?
    /// Names of artists that are like this one.
    func similar(to artist: String) async -> [String]
}

/// Asks the source, as far as the listener's `Internet.*` settings allow, and remembers the answers while the
/// app runs.
@MainActor
final class OnlineInfo {
    static let shared = OnlineInfo()
    /// Set by the streaming part as the app starts.
    var source: OnlineInfoSource?
    /// Told when pictures have come for artists that a page shows.
    var picturesChanged: () -> Void = {}

    private var texts: [String: String] = [:]
    private var pictures: [String: String] = [:]
    private var asked: Set<String> = []
    private var alike: [String: [String]] = [:]
    private var finding: Task<Void, Never>?

    private func allows(_ key: String) -> Bool { Settings.shared.bool("Internet." + key) }

    func biography(of artist: String) async -> String? {
        guard let source, allows("ArtistInfo") else { return nil }
        if let known = texts[artist] { return known }
        let text = await source.biography(of: artist)
        texts[artist] = text
        return text
    }

    func notes(on album: String, by artist: String) async -> String? {
        guard let source, allows("AlbumInfo") else { return nil }
        let key = album + "\n" + artist
        if let known = texts[key] { return known }
        let text = await source.notes(on: album, by: artist)
        texts[key] = text
        return text
    }

    func similar(to artist: String) async -> [String] {
        guard let source, allows("SimilarArtists") else { return [] }
        if let known = alike[artist] { return known }
        let names = await source.similar(to: artist)
        alike[artist] = names
        return names
    }

    func keptPicture(of artist: String) -> String? { allows("ArtistArt") ? pictures[artist] : nil }

    func picture(of artist: String) async -> String? {
        guard let source, allows("ArtistArt"), !artist.isEmpty else { return nil }
        if let known = pictures[artist] { return known }
        guard asked.insert(artist).inserted else { return nil }
        let file = await source.picture(of: artist)
        pictures[artist] = file
        return file
    }

    /// Finds the pictures of a page's artists one after the other, and has it show them a few at a time.
    func findPictures(_ artists: [String]) {
        finding?.cancel()
        guard source != nil, allows("ArtistArt") else { return }
        finding = Task {
            var found = 0
            for artist in artists where pictures[artist] == nil && !asked.contains(artist) {
                if Task.isCancelled { return }
                if await picture(of: artist) != nil { found += 1 }
                if found == 12 {
                    found = 0
                    picturesChanged()
                }
            }
            if found > 0 { picturesChanged() }
        }
    }
}
