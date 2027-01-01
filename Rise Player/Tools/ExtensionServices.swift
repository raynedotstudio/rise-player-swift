import AppKit

/// What extensions may ask of the app, besides what the core knows of by itself.
@MainActor
enum ExtensionServices {
    private static let paths = { (args: JSON) in args["paths"] as? [String] ?? [] }

    /// Those that are answered at once.
    static let now: [String: (JSON) -> Any?] = [
        "player.isOnline": { _ in Streaming.isOnline },
        "player.mpvPath": { _ in Engine.libraryPath },
        "player.hear": { _ in Hearing.want(); return nil },
        "player.closePanel": { _ in Extensions.shared.closePanel(); return nil },
        "player.showPanel": { args in if let panel = args["panel"] as? String, panel == "lyrics" { Commands.run(panel) }; return nil },
        "player.notice": { args in
            Notices.show(args["title"] as? String ?? "", args["message"] as? String ?? "", symbol: args["symbol"] as? String ?? "puzzlepiece.extension")
            return nil
        },
        "player.setPages": { args in Extensions.shared.setPages(args); return nil },
        "library.scan": { _ in Library.shared.scan(); return nil },
        "library.artists": { args in
            Library.shared.recent().flatMap { catalog in catalog.rows(for: [args["path"] as? String ?? ""]).first.map(catalog.artists) }?.filter { !$0.isEmpty }
        },
        "player.beginWriting": { args in
            let player = Player.shared, paths = paths(args)
            return player.now.flatMap { paths.contains($0.path) ? player.engine?.call("letGo", ["paths": paths]) : nil }
        },
        "player.endWriting": { args in
            for path in paths(args) { Artwork.shared.forget(path) }
            Library.shared.scan()
            let held = args["held"] as? JSON
            if let path = held?["path"] as? String, Player.shared.now?.path == path {
                goOn(at: (held?["positionMs"] as? NSNumber)?.int64Value ?? 0, paused: held?["paused"] as? Bool ?? false)
            }
            return nil
        },
    ]

    /// Those that may take a while, as they ask others.
    static let later: [String: (JSON) async -> Any?] = [
        "core.ask": { asked in
            (try? await Streaming.shared.ask("extensions.ask", ["method": asked["method"] ?? "", "args": asked["args"] ?? [:] as JSON, "replacesLast": asked["replacesLast"] ?? false])).flatMap(Core.object)
        },
        "player.songVideo": { args in
            await LivingCovers.songVideo(title: args["title"] as? String ?? "", artist: args["artist"] as? String ?? "", path: args["path"] as? String)?.absoluteString
        },
        "player.artistPhotos": { args in
            let artist = args["name"] as? String ?? ""
            guard Settings.shared.bool("Internet.ArtistArt"), Streaming.isOnline, !artist.isEmpty else { return nil }
            async let one = ServiceInfo.picture(artist: artist)
            let many = Streaming.isOn ? await Streaming.shared.ask([String].self, "artistPictures", ["name": artist]) ?? [] : []
            return many + [await one].compactMap { $0 }
        },
    ]

    /// Has the song go on where it was before its file was written.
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

final class ExtensionPictures: NSObject, RisePictures {
    func picture(for path: String, large: Bool, then: @escaping (NSImage?) -> Void) {
        Task { @MainActor in then(await Artwork.shared.picture(for: path, large ? .large : .card)) }
    }
}

final class ExtensionActivities: NSObject, RiseActivities {
    func start(_ title: String, symbol: String) -> RiseJob { MainActor.assumeIsolated { Job(Activity.shared.start(title, symbol: symbol)) } }

    private final class Job: NSObject, RiseJob, @unchecked Sendable {
        private let job: Activity.Job
        init(_ job: Activity.Job) { self.job = job }
        var isStopped: Bool { job.isStopped }
        func tell(_ detail: String, percent: NSNumber?) { job.tell(detail, percent?.doubleValue) }
        func finish(_ message: String, reveal files: [String]) { DispatchQueue.main.async { self.job.finish(message, reveal: files) } }
        func fail(_ message: String) { DispatchQueue.main.async { self.job.fail(message) } }
    }
}

/// A list of songs for an extension to fill, which is a page like those of the library.
final class ExtensionList: NSObject, RiseSongList {
    /// Kept until somebody else has it: from then on it is the page that keeps this.
    private var held: ExtensionSongPage?
    private weak var page: ExtensionSongPage?

    var willLoad: (() -> Void)?
    var reload: (() -> Void)?
    var open: ((Int) -> Bool)?
    var menu: ((Int) -> NSMenu?)?
    var wrap: ((NSView) -> NSView)?
    var findsIn: String?

    @MainActor override init() {
        super.init()
        let made = ExtensionSongPage(nibName: nil, bundle: nil)
        made.list = self
        (held, page) = (made, made)
    }

    var controller: NSViewController {
        DispatchQueue.main.async { self.held = nil }
        return page ?? NSViewController()
    }

    var selection: IndexSet { MainActor.assumeIsolated { IndexSet(page?.selected ?? []) } }
    func setHeader(_ header: NSView, height: CGFloat) { MainActor.assumeIsolated { page?.setHeader(header, height: height) } }
    func play(from row: Int) { MainActor.assumeIsolated { page?.playFrom(row) } }
    func items(for paths: [String]) -> [NSMenuItem] { MainActor.assumeIsolated { [submenu("Add To", Icon.addTo, Actions.addToMenu(paths))] } }

    func show(_ songs: [[String: Any]], empty: NSView) {
        MainActor.assumeIsolated {
            let text = { (song: JSON, key: String) in song[key] as? String ?? "" }
            page?.show(songs.map { song in
                Entry(title: text(song, "title"), album: "", artist: text(song, "artist"), genre: "", year: 0, trackNumber: 0, trackCount: 0, createdMs: 0, modifiedMs: 0,
                      durationMs: (song["durationMs"] as? NSNumber)?.int64Value ?? 0, rating: nil, fileName: "", paths: [text(song, "path")], isVideo: song["isVideo"] as? Bool ?? false)
            }, empty: empty)
        }
    }
}

final class ExtensionSongPage: SongListPage {
    fileprivate var list: ExtensionList!
    override var findsIn: String? { list.findsIn }

    override func loadView() {
        list.willLoad?()
        super.loadView()
        table.makeMenu = { [weak self] in
            guard let self, let row = index(table.clickedRow) else { return nil }
            return list.menu?(row)
        }
        if let wrap = list.wrap { view = wrap(view) }
    }

    override func reload() { list.reload?() }
    override func play(from index: Int) { if list.open?(index) != true { super.play(from: index) } }
    fileprivate func playFrom(_ index: Int) { super.play(from: index) }
}
