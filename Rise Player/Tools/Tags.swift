import AppKit

/// One of the fields the core can edit, by its name there.
struct TagField {
    let id: String
    let title: String
    var isNumber = false
    /// It can have several values, with a semicolon between them.
    var isList = false

    static let song: [[TagField]] = [
        [.init(id: "title", title: "Title"), .init(id: "artist", title: "Artists", isList: true), .init(id: "album", title: "Album"),
         .init(id: "albumArtist", title: "Album artist", isList: true), .init(id: "genres", title: "Genre", isList: true), .init(id: "year", title: "Release year", isNumber: true)],
        [.init(id: "track", title: "Track", isNumber: true), .init(id: "trackCount", title: "of", isNumber: true),
         .init(id: "disc", title: "Disc", isNumber: true), .init(id: "discCount", title: "of", isNumber: true)],
        [.init(id: "subtitle", title: "Subtitle"), .init(id: "composers", title: "Composers", isList: true), .init(id: "conductor", title: "Conductor"),
         .init(id: "grouping", title: "Grouping"), .init(id: "beatsPerMinute", title: "BPM", isNumber: true), .init(id: "publisher", title: "Label"),
         .init(id: "encodedBy", title: "Encoded by"), .init(id: "copyright", title: "Copyright")],
        [.init(id: "comment", title: "Comments")],
    ]

    static let video: [[TagField]] = [
        [.init(id: "title", title: "Title"), .init(id: "subtitle", title: "Subtitle"), .init(id: "genres", title: "Genre", isList: true),
         .init(id: "year", title: "Release year", isNumber: true), .init(id: "ageRating", title: "Age rating")],
        [.init(id: "description", title: "Description")],
        [.init(id: "artist", title: "Cast", isList: true), .init(id: "directors", title: "Directors", isList: true), .init(id: "producers", title: "Producers", isList: true),
         .init(id: "writers", title: "Writers", isList: true), .init(id: "composers", title: "Composers", isList: true)],
        [.init(id: "show", title: "TV show"), .init(id: "season", title: "Season", isNumber: true), .init(id: "episode", title: "Episode", isNumber: true), .init(id: "network", title: "Network")],
        [.init(id: "publisher", title: "Studio"), .init(id: "keywords", title: "Tags", isList: true), .init(id: "encodedBy", title: "Encoded by"), .init(id: "copyright", title: "Copyright")],
        [.init(id: "comment", title: "Comments")],
    ]

    /// Those that are for more than a line.
    static let long: Set<String> = ["comment", "description"]
}

/// What the tags of one or several files are.
struct TagSheet {
    struct Song {
        var path: String
        var isKnown: Bool
        var title: String
        var track: Int
        var disc: Int
        var durationMs: Int64
    }

    struct Shared { var text: String; var count: Int }

    let paths: [String]
    let isVideo: Bool
    /// Whether anything can be saved.
    var canEdit = false
    var holdsLyrics = false
    /// The fields as text. One that differs between the files is blank, and in `mixed`.
    var texts: [String: String] = [:]
    var mixed: Set<String> = []
    var values: [String: [Shared]] = [:]
    var rating: Double = 0
    var artwork: Data?
    var songs: [Song] = []
    var fileName = ""
    var kind = ""
    var folder = ""
    var bytes: Int64?
    var created: Date?
    var modified: Date?
    var durationMs: Int64 = 0

    static let numbers = Set((TagField.song + TagField.video).flatMap { $0 }.filter(\.isNumber).map(\.id))

    /// Reads files. This takes as long as they are large and slow, so not on the main thread.
    static func read(_ paths: [String]) -> TagSheet {
        var sheet = TagSheet(paths: paths, isVideo: paths.allSatisfy(Core.isVideo))
        let date = { (value: Any?) in (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        let details: JSON
        let facts: JSON
        if paths.count == 1 {
            guard let shown = askCore("tags.shown", ["item": ["path": paths[0], "isVideo": sheet.isVideo]]) as? JSON else { return sheet }
            details = shown["details"] as? JSON ?? [:]
            facts = shown
            sheet.canEdit = shown["isLocal"] as? Bool == true && askCore("tags.read", ["path": paths[0]]) != nil
            sheet.holdsLyrics = shown["holdsLyrics"] as? Bool ?? false
            sheet.fileName = shown["fileName"] as? String ?? ""
            sheet.kind = shown["kind"] as? String ?? ""
            sheet.folder = shown["folder"] as? String ?? ""
        } else {
            guard let album = askCore("tags.readAlbum", ["paths": paths]) as? JSON else { return sheet }
            details = album["details"] as? JSON ?? [:]
            facts = album["files"] as? JSON ?? [:]
            sheet.mixed = Set(album["mixed"] as? [String] ?? [])
            for (name, all) in album["values"] as? [String: [JSON]] ?? [:] {
                sheet.values[name] = all.map { Shared(text: $0["text"] as? String ?? "", count: ($0["count"] as? NSNumber)?.intValue ?? 0) }
            }
            sheet.songs = (album["songs"] as? [JSON] ?? []).map { song in
                let number = { (name: String) in (song[name] as? NSNumber)?.int64Value ?? 0 }
                return Song(path: song["path"] as? String ?? "", isKnown: song["isKnown"] as? Bool ?? false, title: song["title"] as? String ?? "",
                            track: Int(number("track")), disc: Int(number("disc")), durationMs: number("durationMs"))
            }
            sheet.canEdit = sheet.songs.contains(where: \.isKnown)
            sheet.kind = (facts["kinds"] as? [String] ?? []).joined(separator: ", ")
            sheet.folder = facts["folder"] as? String ?? ""
        }
        for (name, value) in details {
            if let text = value as? String, name != "artwork" { sheet.texts[name] = text }
            if numbers.contains(name), let number = value as? NSNumber { sheet.texts[name] = number.intValue == 0 ? "" : number.stringValue }
        }
        sheet.rating = (details["rating"] as? NSNumber)?.doubleValue ?? 0
        sheet.artwork = (details["artwork"] as? String).flatMap { Data(base64Encoded: $0) }
        sheet.durationMs = paths.count == 1 ? (details["durationMs"] as? NSNumber)?.int64Value ?? 0 : sheet.songs.reduce(0) { $0 + $1.durationMs }
        sheet.bytes = (facts["bytes"] as? NSNumber)?.int64Value
        sheet.created = date(facts["createdMs"])
        sheet.modified = date(facts["modifiedMs"])
        return sheet
    }

    /// The separate values in the text of a list.
    static func parts(_ text: String, saved: String) -> [String] { askCore("tags.values", ["text": text, "saved": saved]) as? [String] ?? [] }
    static func text(of parts: [String]) -> String { askCore("tags.textOf", ["values": parts]) as? String ?? parts.joined(separator: "; ") }
}

/// What the listener changed, for the core to write.
struct TagChange {
    struct Song { var path: String; var isKnown: Bool; var title: String; var track: String; var disc: String; var before: TagSheet.Song }

    /// Only the fields that are to be different.
    var texts: [String: String] = [:]
    var rating: Double?
    /// Empty takes the picture away.
    var artwork: Data?
    /// What to do with the values of a field that differs, as `tags.valueChange` says it.
    var values: [String: JSON] = [:]
    var songs: [Song] = []
    var subtitlesToRemove: [Int] = []
    var subtitlesToAdd: [JSON] = []
    var created: Date?
    var modified: Date?

    var edit: JSON {
        var edit: JSON = texts
        edit["rating"] = rating
        edit["artwork"] = artwork?.base64EncodedString()
        return edit
    }

    private static func text(_ number: Int) -> String { number == 0 ? "" : String(number) }

    var changedSongs: [Song] {
        songs.filter { $0.title != $0.before.title || $0.track != Self.text($0.before.track) || $0.disc != Self.text($0.before.disc) }
    }

    var isEmpty: Bool {
        texts.isEmpty && rating == nil && artwork == nil && values.isEmpty && changedSongs.isEmpty && subtitlesToRemove.isEmpty
            && subtitlesToAdd.isEmpty && created == nil && modified == nil
    }

    /// Writes it. Gives what could not be written, in words, or null when all was. Not on the main thread.
    func write(_ paths: [String], isVideo: Bool) -> String? {
        // The tags are written into the file itself, which would be broken if the disk were full halfway.
        let more = Int64(artwork?.count ?? 0) * Int64(paths.count) + 1 << 20
        for path in paths {
            let size = subtitlesToAdd.isEmpty && subtitlesToRemove.isEmpty ? 0 : ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64 ?? 0)
            if let problem = Room.problem(path, needs: more + size) { return problem }
        }
        do {
            if paths.count == 1 {
                var change: JSON = ["path": paths[0], "isVideo": isVideo, "edit": edit]
                if !subtitlesToRemove.isEmpty || !subtitlesToAdd.isEmpty { change["subtitles"] = ["remove": subtitlesToRemove, "add": subtitlesToAdd] }
                change["createdMs"] = created.map { Int64($0.timeIntervalSince1970 * 1000) }
                change["modifiedMs"] = modified.map { Int64($0.timeIntervalSince1970 * 1000) }
                let done = Core.object(try Core.call("tags.save", ["change": change])) as? Bool ?? false
                return done ? nil : "Could not write metadata to this file."
            }
            let typed = songs.map { song -> JSON in
                ["path": song.path, "isKnown": song.isKnown, "title": song.title, "track": song.track, "disc": song.disc,
                 "before": ["path": song.path, "title": song.before.title, "track": Self.text(song.before.track), "disc": Self.text(song.before.disc)]]
            }
            guard let update = Core.object(try Core.call("tags.albumUpdate", ["edit": edit, "values": values, "songs": typed])) as? JSON else { return nil }
            let failed = Core.object(try Core.call("tags.writeAlbum", update)) as? [JSON] ?? []
            guard let first = failed.first?["path"] as? String else { return nil }
            return "\(failed.count) of \(paths.count) files could not be saved, starting with \((first as NSString).lastPathComponent)."
        } catch { return error.localizedDescription }
    }
}

/// The files as they were, for undoing. On the Mac's own disk a copy takes neither time nor room.
final class FileCopies {
    private var copies: [(original: URL, copy: URL)] = []
    private var folders: [URL] = []

    /// Null when that would need a lot of room.
    init?(_ paths: [String]) {
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let facts = try? url.resourceValues(forKeys: [.volumeSupportsFileCloningKey, .fileSizeKey])
            guard facts?.volumeSupportsFileCloning == true || (facts?.fileSize ?? .max) < 64 << 20,
                  let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            else { return nil }
            folders.append(folder)
            let copy = folder.appendingPathComponent(url.lastPathComponent)
            guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return nil }
            copies.append((url, copy))
        }
    }

    deinit { folders.forEach { try? FileManager.default.removeItem(at: $0) } }

    var paths: [String] { copies.map(\.original.path) }

    func putBack() throws {
        for (original, copy) in copies {
            _ = try FileManager.default.replaceItemAt(original, withItemAt: copy)
        }
    }
}

/// Lets the player go of files that are about to be written, and has it go on afterwards.
@MainActor
enum Writing {
    static func to<T>(_ paths: [String], _ work: @escaping () -> T) async -> T {
        let player = Player.shared
        let held = player.now.flatMap { paths.contains($0.path) ? player.engine?.call("letGo", ["paths": paths]) as? JSON : nil }
        let result = try! await away(work)
        for path in paths { Artwork.shared.forget(path) }
        Library.shared.scan()
        if let path = held?["path"] as? String, player.now?.path == path {
            goOn(at: (held?["positionMs"] as? NSNumber)?.int64Value ?? 0, paused: held?["paused"] as? Bool ?? false)
        }
        return result
    }

    private static func goOn(at position: Int64, paused: Bool) {
        let player = Player.shared
        guard let path = player.now?.path else { return }
        player.jump(to: player.queue.index)
        Task {
            for _ in 0 ..< 100 where player.isBusy { try? await Task.sleep(for: .milliseconds(50)) }
            guard player.now?.path == path, !player.isBusy else { return }
            if position > 0 { player.seek(to: position) }
            if paused { player.togglePause() }
        }
    }
}
