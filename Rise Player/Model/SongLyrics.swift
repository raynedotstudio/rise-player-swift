import AppKit
import Combine
import UniformTypeIdentifiers

/// The lyrics of what plays, for whoever shows them, and what the listener can do with them.
@MainActor
final class SongLyrics: ObservableObject {
    static let shared = SongLyrics()

    @Published private(set) var sheet: LyricsSheet?
    @Published private(set) var credits: SongCredits?
    @Published private(set) var isLooking = false
    /// Goes up when they are to look another way.
    @Published private(set) var version = 0
    private(set) var settings: JSON = LyricsFinder.settings
    private var song: String?
    private var finding: Task<Void, Never>?
    private var watchers = 0
    private var follow: Set<AnyCancellable> = []

    private init() {
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, note.object as? String == "Lyrics" else { return }
            let before = settings
            settings = LyricsFinder.settings
            let sources = ["internetFallback", "internetUntimed", "unison", "lrcmux", "lrclib"]
            let asksOthers = sources.contains { before[$0] as? Bool != self.settings[$0] as? Bool }
            if asksOthers { song = nil; find() } else { version += 1 }
            if number("showCredits") == 1, credits == nil { findCredits() }
        }.store(in: &follow)
        // The length is only known once the song plays, and the services want it.
        Player.shared.$now.combineLatest(Player.shared.$isBusy).receive(on: RunLoop.main).sink { [weak self] _ in self?.find() }.store(in: &follow)
    }

    func number(_ key: String) -> Double { (settings[key] as? NSNumber)?.doubleValue ?? 0 }
    var offset: Double { number("syncOffsetMs") }

    /// Nobody is asked for lyrics that nobody looks at.
    func watch() { watchers += 1; find() }
    func leave() { watchers -= 1 }

    private var question: JSON? {
        guard let now = Player.shared.now else { return nil }
        return ["path": now.path, "title": now.title, "artist": now.artist, "album": now.album, "seconds": Int(Player.shared.duration / 1000)]
    }

    private func find() {
        guard let now = Player.shared.now else { return forget() }
        guard watchers > 0, !Player.shared.isBusy, now.path != song else {
            if now.path != song { forget() }
            return
        }
        song = now.path
        show(nil)
        credits = nil
        guard !now.isVideo else { return }
        look { await LyricsFinder.shared.find(path: now.path, title: now.title, artist: now.artist, album: now.album, seconds: Int(Player.shared.duration / 1000)) }
        findCredits()
    }

    private func forget() {
        song = nil
        finding?.cancel()
        isLooking = false
        if sheet != nil { show(nil) }
        credits = nil
    }

    private func look(_ how: @escaping () async -> LyricsSheet?, otherwise: String? = nil) {
        finding?.cancel()
        isLooking = true
        let path = song
        finding = Task { [weak self] in
            let found = await how()
            guard !Task.isCancelled, let self, song == path else { return }
            isLooking = false
            if found != nil || otherwise == nil { show(found) } else if let otherwise { Notices.show("No lyrics found", otherwise, symbol: "quote.bubble") }
        }
    }

    private func findCredits() {
        guard number("showCredits") == 1, let question, let song else { return }
        Task {
            let found = await LyricsFinder.shared.credits(question, online: settings["internetFallback"] as? Bool ?? false)
            if self.song == song, found?.isEmpty == false { credits = found }
        }
    }

    private func show(_ sheet: LyricsSheet?) {
        self.sheet = sheet?.rows.isEmpty == false ? sheet : nil
        Player.shared.clock.lines(self.sheet?.isTimed == true ? self.sheet!.rows.map(\.startMs) : [])
        version += 1
    }

    // MARK: What the listener asks for

    func searchAgain() { song = nil; watchers == 0 ? RootViewController.current?.showPanel(.lyrics) : find() }

    func choose(_ service: LyricsFinder.Service) {
        guard let question else { return }
        look({ await LyricsFinder.shared.find(question, from: service) }, otherwise: "\(service.title) doesn’t have this song.")
    }

    func nudge(_ ms: Double) { change(["syncOffsetMs": Int(min(max(offset + ms, -2000), 2000))]) }
    func change(_ changes: JSON) { LyricsFinder.change(changes) }

    func copy() {
        guard let sheet else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sheet.rows.map { $0.kind == "interlude" ? "" : $0.text }.joined(separator: "\n"), forType: .string)
    }

    func open(_ file: URL) {
        guard let body = try? Data(contentsOf: file) else {
            return Notices.show("Couldn’t open the lyrics", file.lastPathComponent, symbol: "exclamationmark.triangle")
        }
        // The core reads the lyrics beside a song in one go, so the file is put beside a name of its own.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? body.write(to: folder.appendingPathComponent("song.lrc"))
        try? Data().write(to: folder.appendingPathComponent("song.mp3"))
        let read = try? Core.decode(LyricsSheet.self, Core.call("lyrics.read", ["path": folder.appendingPathComponent("song.mp3").path]))
        guard let read, !read.rows.isEmpty else { return Notices.show("There are no lyrics in this file", file.lastPathComponent, symbol: "quote.bubble") }
        finding?.cancel()
        isLooking = false
        song = Player.shared.now?.path
        show(read)
    }

    /// Those of Unison are not to be copied into files.
    var canKeep: Bool { sheet.map { $0.credit.sourceName != "Unison" } ?? false }
    var canEmbed: Bool { canKeep && sheet?.isTimed == true && Player.shared.now.map { !$0.path.contains("://") } == true }

    /// Writes them into the song's own file, which only takes them while it has none.
    func embed() {
        guard let sheet, let path = song else { return }
        Task {
            let lrc = sheet.lrc
            let done = await Task.detached { Room.problem(path, needs: 1 << 20) == nil && (try? Core.call("lyrics.embed", ["path": path, "lrc": lrc])).flatMap(Core.object) as? Bool ?? false }.value
            Notices.show(done ? "Lyrics saved in the song" : "The lyrics weren’t saved", done ? (path as NSString).lastPathComponent : "The song has lyrics already, or its file can’t hold any.", symbol: "quote.bubble")
        }
    }
}

extension Actions {
    static func openLyrics() {
        choose("Open", types: ["lrc", "txt"].compactMap { UTType(filenameExtension: $0) }) { SongLyrics.shared.open($0) }
    }

    static func saveLyrics() {
        guard let sheet = SongLyrics.shared.sheet, let now = Player.shared.now else { return }
        save(now.title.replacingOccurrences(of: "/", with: "-") + (sheet.isTimed ? ".lrc" : ".txt")) { path in
            do { try sheet.lrc.write(toFile: path, atomically: true, encoding: .utf8) } catch {
                Notices.show("Couldn’t save the lyrics", error.localizedDescription, symbol: "exclamationmark.triangle")
            }
        }
    }

    static func addAudio() {
        choose("Add", types: Core.formats.audio.compactMap { UTType(filenameExtension: String($0.dropFirst())) }) { url in
            Player.shared.add(track: url.path, of: "audio")
        }
    }

    static func shapeVideo() {
        ask("Custom aspect ratio", "Type a ratio such as 2.39 or 16:10.", placeholder: "16:9", confirm: "Apply") { text in
            if !Picture.shared.setShape(typed: text) { Notices.show("This isn’t an aspect ratio", text, symbol: "exclamationmark.triangle") }
        }
    }

    static func chooseSpeed() {
        ask("Playback speed", "From 10 to 400 percent.", value: "\(Int((Player.shared.speed * 100).rounded()))", placeholder: "100", confirm: "Set") { text in
            if let percent = Double(text.filter { $0.isNumber || $0 == "." }) { Player.shared.choose(speed: percent / 100) }
        }
    }

    static func saveQueue() {
        let queue = Player.shared.queue
        newPlaylist(queue.order.map { queue.files[$0] }.filter { !Core.source(of: $0).disc })
    }

    static func share(from view: NSView?) {
        guard let now = Player.shared.now, let view = view ?? RootViewController.current?.view else { return }
        let item: Any? = now.path.contains("://") ? URL(string: now.path) : URL(fileURLWithPath: now.path)
        guard let item else { return }
        NSSharingServicePicker(items: [item]).show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }

    static func showInFinder() {
        guard let now = Player.shared.now, !now.path.contains("://") else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: now.path)])
    }
}
