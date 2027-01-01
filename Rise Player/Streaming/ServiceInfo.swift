import AppKit

/// Words and pictures about artists and albums from Apple Music's public pages, which need no account. Each is only
/// asked for when its setting allows it, and is kept, so that it is asked for once.
enum ServiceInfo {
    private struct Page: Decodable { var bio: String?; var albumNotes: String?; var albumCredits: String?; var similarArtists: [String] }

    /// The settings below this one follow it.
    private static func may(_ key: String) -> Bool {
        let settings = Settings.shared
        return settings.bool("Internet.ArtistArt") && (key == "Internet.ArtistArt" || settings.bool(key)) && Streaming.isOnline
    }

    private static var pages: String { Folders.cache + "/pages" }

    private static func page(artist: String) async -> Page? {
        guard !artist.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return await Streaming.shared.ask(Page.self, "artistPage", ["name": artist, "id": NSNull(), "priority": "page", "folder": pages])
    }

    /// These are as Apple writes them, with a few tags.
    static func biography(artist: String) async -> String? {
        guard may("Internet.ArtistInfo") else { return nil }
        return await page(artist: artist)?.bio
    }

    /// What stands under the songs of an album: when it came out, how many songs of what length it has, and whose recording it is.
    struct Credits {
        let lines: [String]
        /// How many songs the whole album has.
        let count: Int?

        init?(_ text: String?) {
            lines = (text ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !lines.isEmpty else { return nil }
            count = lines.lazy.filter { !Self.isRight($0) }.compactMap { $0.wholeMatch(of: #/(\d+) songs?\b.*/#).flatMap { Int($0.1) } }.first
        }

        private static func isRight(_ line: String) -> Bool { line.contains("℗") || line.contains("©") }
        /// The day, and whose it is, without the count, which is another for who has only some of it.
        var day: String? { lines.first.flatMap { !Self.isRight($0) && $0.wholeMatch(of: #/\d+ songs?\b.*/#) == nil ? $0 : nil } }
        var rights: [String] { lines.filter(Self.isRight) }
    }

    /// The album among the artist's own on Apple Music. One with only a like name is not the same, as others have albums of that name too.
    /// Another edition of it has the same credits, though not the same songs.
    private static func match(_ title: String, by artist: String, song: String?) async -> (album: OnlineAlbum, isSame: Bool)? {
        guard !artist.isEmpty else { return nil }
        let albums = await Streaming.shared.ask([OnlineAlbum].self, "publicArtistAlbums", ["name": artist]) ?? []
        if let found = pick(title, albums) { return found }
        // That list is a short one, without singles and some explicit albums. The songs of an album lead to it too.
        var other: (album: OnlineAlbum, isSame: Bool)?
        for name in [title] + [song].compactMap({ $0 }).filter({ $0 != title }) {
            guard let found = pick(title, await AppleStore.albums(of: name, by: artist)) else { continue }
            if found.isSame { return found }
            other = other ?? found
        }
        return other
    }

    private static func pick(_ title: String, _ albums: [OnlineAlbum]) -> (album: OnlineAlbum, isSame: Bool)? {
        func plain(_ name: String) -> String {
            name.replacing("’", with: "'").replacing(#/\s+-\s+(Single|EP)$/#.ignoresCase(), with: "")
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
        }
        func bare(_ name: String) -> String { plain(name.replacing(#/\s*[\(\[][^\)\]]*[\)\]]/#, with: "")) }
        func best(_ found: [OnlineAlbum]) -> OnlineAlbum? { found.max { ($0.isClean ? 0 : 1, $0.trackCount) < ($1.isClean ? 0 : 1, $1.trackCount) } }
        if let same = best(albums.filter { plain($0.title) == plain(title) }) { return (same, true) }
        return bare(title).isEmpty ? nil : best(albums.filter { bare($0.title) == bare(title) }).map { ($0, false) }
    }

    struct Album {
        var notes: String?
        var credits: Credits?
        /// It on Apple Music, where that has the very same one.
        var same: OnlineAlbum?
    }

    static func album(_ title: String, artist: String, url: String? = nil, song: String? = nil) async -> Album? {
        guard may("Internet.AlbumInfo"), !title.isEmpty else { return nil }
        let isApple = url.flatMap(Service.init(path:)) == .appleMusic
        let found = isApple ? nil : await match(title, by: artist, song: song)
        // With only its address, the page of another by its name is never read in its place.
        if let link = isApple ? url : found?.album.url, let page = await Streaming.shared.ask(Page.self, "albumPage", ["title": "", "artist": artist, "url": link, "folder": pages]) {
            return Album(notes: page.albumNotes, credits: Credits(page.albumCredits), same: found.flatMap { $0.isSame ? $0.album : nil })
        }
        let page = await Streaming.shared.ask(Page.self, "albumPage", ["title": title, "artist": artist, "url": NSNull(), "folder": pages])
        return page.map { Album(notes: $0.albumNotes) }
    }

    static func notes(album: String, artist: String, url: String? = nil) async -> String? { await self.album(album, artist: artist, url: url)?.notes }

    /// The names of artists who are alike.
    static func related(artist: String) async -> [String] {
        guard may("Internet.SimilarArtists") else { return [] }
        return await page(artist: artist)?.similarArtists ?? []
    }

    /// The file of an artist's picture. `isList` lets a page that is open go first.
    static func picture(artist: String, isList: Bool = false) async -> String? { await picture(artist, "photo", isList) }

    /// An artist's name as they write it, so that it stands out on a light or dark page.
    static func logo(artist: String, onLight: Bool, isList: Bool = false) async -> NSImage? {
        guard let file = await picture(artist, "logo", isList) else { return nil }
        return await Task.detached {
            let fitting = (try? Core.call("pictures.logoFor", ["logo": file, "onLight": onLight])).flatMap(Core.object) as? String
            return NSImage(contentsOfFile: fitting ?? file)
        }.value
    }

    private static func picture(_ artist: String, _ kind: String, _ isList: Bool) async -> String? {
        guard may("Internet.ArtistArt"), !artist.isEmpty else { return nil }
        let keeps = Settings.shared.bool("Library.Cache.ArtistArt")
        let folder = Streaming.pictures(keeps ? "artists" : "passing")
        return await Streaming.shared.ask(String.self, "artistPicture", ["name": artist, "picture": kind, "id": NSNull(), "priority": isList ? "list" : "page",
                                                                        "folder": folder, "pagesFolder": keeps ? pages : NSNull()])
    }

    /// Without the tags, on one line or several.
    static func plain(_ html: String) -> String? {
        struct Part: Decodable { var text: String; var isLineBreak: Bool }
        let parts = (try? Core.call("artists.biography", ["html": html])).flatMap { try? Core.decode([Part].self, $0) }
        let text = parts.map { $0.map { $0.isLineBreak ? "\n" : $0.text }.joined() } ?? html
        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return bare.isEmpty ? nil : bare
    }
}

/// Answers the pages of the library.
@MainActor
final class ServiceInfoSource: OnlineInfoSource {
    func biography(of artist: String) async -> String? { await ServiceInfo.biography(artist: artist) }
    func notes(on album: String, by artist: String) async -> String? { await ServiceInfo.notes(album: album, artist: artist) }
    func picture(of artist: String) async -> String? { await ServiceInfo.picture(artist: artist, isList: true) }
    func similar(to artist: String) async -> [String] { await ServiceInfo.related(artist: artist) }
}

/// Covers that move: Apple's motion artwork for albums and artists, and the short films Spotify shows with a song.
/// Each gives an address that mpv or AVPlayer plays, without sound and over and over.
enum LivingCovers {
    static var isOn: Bool { Settings.shared.bool("Library.AnimatedArt") && Streaming.isOn && Streaming.isOnline }

    /// The top of a page: its film, and Apple's colour for it.
    struct Hero: Decodable {
        var video: String?
        var background: Int?
        var url: URL? { LivingCovers.isOn ? video.flatMap(URL.init(string:)) : nil }
        var colour: NSColor? {
            background.map { NSColor(srgbRed: CGFloat($0 >> 16 & 255) / 255, green: CGFloat($0 >> 8 & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1) }
        }
    }

    /// `pixels` is how large it is shown, which decides how much is fetched.
    static func album(_ title: String, artist: String, url: String? = nil, pixels: Int) async -> URL? {
        guard isOn, !title.isEmpty else { return nil }
        let hero = await Streaming.shared.ask(Hero.self, "albumHero", ["title": title, "artist": artist, "url": url ?? NSNull(), "folder": Folders.cache + "/pages", "motion": pixels])
        return hero?.video.flatMap(URL.init(string:))
    }

    static func artist(_ name: String, id: Any = NSNull(), pixels: Int) async -> Hero? {
        guard Streaming.isOnline, Settings.shared.bool("Internet.ArtistArt"), !name.isEmpty else { return nil }
        return await Streaming.shared.ask(Hero.self, "artistHero", ["name": name, "id": id, "folder": Folders.cache + "/pages", "motion": isOn ? pixels : NSNull()])
    }

    /// Of the first album among these songs that has one, for the cover of a playlist.
    static func first(of songs: [Entry], pixels: Int) async -> URL? {
        guard isOn, !songs.isEmpty else { return nil }
        let asked = songs.prefix(100).map { ["album": $0.album, "artist": $0.artist, "isVideo": $0.isVideo] as JSON }
        return await Streaming.shared.ask(Hero.self, "firstMovingAlbum", ["songs": asked, "folder": Folders.cache + "/pages", "motion": pixels])?.url
    }

    /// Spotify's film of an album's song, for behind its page.
    static func header(album: String, artist: String, path: String?) async -> URL? {
        await canvas(title: album, artist: artist, path: path)
    }

    /// What Spotify shows while a song plays. Only for who is signed in there.
    static func canvas(title: String, artist: String, path: String?) async -> URL? {
        guard isOn else { return nil }
        return await songVideo(title: title, artist: artist, path: path)
    }

    /// The same for the visualiser, which was asked for by itself.
    static func songVideo(title: String, artist: String, path: String?) async -> URL? {
        guard Streaming.isOn, Streaming.isOnline, StreamingAccountsState.hasSpotify, !title.isEmpty else { return nil }
        let video = await Streaming.shared.ask(String.self, "songCanvas", ["title": title, "artist": artist, "path": path ?? NSNull()])
        return video.flatMap(URL.init(string:))
    }

    /// The whole film as a file, for a player that cannot open Apple's address by itself.
    static func file(_ playlist: URL) async -> Data? { await Streaming.shared.file("artworkFile", ["playlist": playlist.absoluteString]) }
}

enum StreamingAccountsState {
    static var hasSpotify: Bool { Streaming.shared.services.contains(.spotify) }
}
