import AppKit
import Combine
import DiskArbitration

/// What the library doesn't know, such as the songs of a CD, but is shown and played like the rest.
final class Outside: @unchecked Sendable {
    static let shared = Outside()
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var covers: [String: NSImage] = [:]

    func add(_ songs: [Entry], cover: NSImage?) {
        lock.withLock {
            for song in songs {
                guard let path = song.paths.first else { continue }
                entries[path] = song
                covers[path] = cover
            }
        }
    }

    func remove(_ paths: [String]) {
        lock.withLock {
            for path in paths {
                entries[path] = nil
                covers[path] = nil
            }
        }
    }

    func cover(of path: String) -> NSImage? { lock.withLock { covers[path] } }
    func entry(_ path: String) -> Entry? { lock.withLock { entries[path] } }
    func fill(_ rows: [Entry]) -> [Entry] {
        lock.withLock { entries.isEmpty ? rows : rows.map { row in row.paths.first.flatMap { entries[$0] } ?? row } }
    }
}

struct AudioDisc {
    struct Track { var number: Int; var durationMs: Int64; var path: String; var title: String; var artist: String }

    /// Such as `/dev/disk4`.
    var device: String
    var id: String
    var title = "Audio CD"
    var artist = ""
    var genre = ""
    var year = 0
    var tracks: [Track]
    var cover: Data?
    fileprivate var text: JSON = [:]

    var page: String { "cd:" + device }
    var paths: [String] { tracks.map(\.path) }

    /// From what `cd.read` says.
    init(_ found: JSON, device: String) {
        self.device = device
        id = found["discId"] as? String ?? ""
        text = found["text"] as? JSON ?? [:]
        tracks = (found["tracks"] as? [JSON] ?? []).map { track in
            Track(number: (track["number"] as? NSNumber)?.intValue ?? 0, durationMs: (track["duration"] as? NSNumber)?.int64Value ?? 0, path: track["path"] as? String ?? "", title: "", artist: "")
        }
        name(nil)
    }

    /// Names it all by the text on the disc, then by the release it was looked up as.
    mutating func name(_ release: JSON?) {
        let unknown: JSON = ["title": "Audio CD", "artist": "Unknown Artist", "tracks": tracks.map { ["title": "Track \($0.number)", "artist": ""] }]
        let args: JSON = ["numbers": tracks.map(\.number), "text": text, "release": release ?? NSNull(), "unknown": unknown]
        guard let names = askCore("cd.nameDisc", args) as? JSON else { return }
        title = names["title"] as? String ?? title
        artist = names["artist"] as? String ?? artist
        for (index, track) in (names["tracks"] as? [[String: String]] ?? []).enumerated() where tracks.indices.contains(index) {
            tracks[index].title = track["title"] ?? ""
            tracks[index].artist = track["artist"] ?? ""
        }
        genre = release?["genre"] as? String ?? genre
        year = (release?["year"] as? NSNumber)?.intValue ?? year
    }

    var songs: [Entry] {
        tracks.map { track in
            Entry(title: track.title, album: title, artist: track.artist, genre: genre, year: year, trackNumber: track.number, trackCount: tracks.count,
                  createdMs: 0, modifiedMs: 0, durationMs: track.durationMs, rating: nil, fileName: "", paths: [track.path], isVideo: false)
        }
    }
}

struct VideoDisc: Equatable {
    var name: String
    /// What plays it: `bd://` or `dvd://` with the folder.
    var address: String
    /// Where the Mac shows its files.
    var folder: String

    var isBluRay: Bool { address.hasPrefix("bd:") }
    var page: String { "disc:" + folder }
}

/// The discs in this Mac's drives. The system tells of each as it comes and goes, so waiting for one
/// costs nothing.
@MainActor
final class Discs: NSObject {
    static let shared = Discs()

    /// Finds a disc on the internet, by its id and number of tracks: the release as the core's `discRelease`
    /// gives it, and its cover. Set by the part that goes online.
    static var lookUp: ((_ id: String, _ tracks: Int) async -> (release: JSON, cover: Data?)?)?

    private(set) var audio: [AudioDisc] = []
    private(set) var video: [VideoDisc] = []
    private(set) var copying: Set<String> = []
    private var session: DASession?
    private var follow: Set<AnyCancellable> = []

    func watch() {
        guard session == nil, let session = DASessionCreate(nil) else { return }
        self.session = session
        let matching = [kDADiskDescriptionMediaKindKey as String: "IOCDMedia", kDADiskDescriptionMediaWholeKey as String: true] as CFDictionary
        let me = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, matching, { disk, me in Discs.told(disk, me, isThere: true) }, me)
        DARegisterDiskDisappearedCallback(session, matching, { disk, me in Discs.told(disk, me, isThere: false) }, me)
        DASessionSetDispatchQueue(session, .main)
        let centre = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            centre.publisher(for: name).sink { [weak self] _ in MainActor.assumeIsolated { self?.lookAtVolumes() } }.store(in: &follow)
        }
        lookAtVolumes()
    }

    private nonisolated static func told(_ disk: DADisk, _ me: UnsafeMutableRawPointer?, isThere: Bool) {
        guard let me, let name = DADiskGetBSDName(disk).map({ "/dev/" + String(cString: $0) }) else { return }
        let discs = Unmanaged<Discs>.fromOpaque(me).takeUnretainedValue()
        MainActor.assumeIsolated { isThere ? discs.read(name) : discs.gone(name) }
    }

    /// A disc takes a moment to spin up, and longer to be read.
    private func read(_ device: String) {
        Task {
            do {
                guard let found = try await away({ Core.object(try Core.call("cd.read", ["device": device])) }) as? JSON else { return }
                add(AudioDisc(found, device: device), opens: true)
            } catch { Notices.show("Unable to read the audio CD", error.localizedDescription, symbol: "opticaldisc") }
        }
    }

    func add(_ disc: AudioDisc, opens: Bool) {
        // One with only data on it is not for this app.
        guard !disc.tracks.isEmpty else { return }
        audio.removeAll { $0.device == disc.device }
        audio.append(disc)
        keep(disc)
        if opens, NSApp.isActive, RootViewController.current?.isShowingPlayer == false { RootViewController.current?.go(.custom(Self.page(of: disc))) }
        guard let lookUp = Self.lookUp, !disc.id.isEmpty else { return }
        Task {
            guard let found = await lookUp(disc.id, disc.tracks.count), let index = audio.firstIndex(where: { $0.device == disc.device && $0.id == disc.id }) else { return }
            audio[index].name(found.release)
            audio[index].cover = found.cover
            keep(audio[index])
        }
    }

    private func keep(_ disc: AudioDisc) {
        Outside.shared.add(disc.songs, cover: disc.cover.flatMap { Artwork.shrink($0, to: 1200) })
        disc.paths.forEach(Artwork.shared.forget)
        list()
    }

    func gone(_ device: String) {
        guard let disc = audio.first(where: { $0.device == device }) else { return }
        audio.removeAll { $0.device == device }
        if let now = Player.shared.now?.path, disc.paths.contains(now) { Player.shared.stop() }
        Outside.shared.remove(disc.paths)
        list()
        leave(disc.page)
    }

    /// Finds the films among the discs that the Mac shows, or a disc image that is open.
    private func lookAtVolumes() {
        Task {
            let found = try? await away { () -> [VideoDisc] in
                let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsEjectableKey, .volumeIsReadOnlyKey, .volumeLocalizedNameKey]
                return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []).compactMap { url in
                    // A disc can't be written to. Anything else would be woken up for nothing.
                    guard let facts = try? url.resourceValues(forKeys: Set(keys)), facts.volumeIsLocal == true, facts.volumeIsEjectable == true, facts.volumeIsReadOnly == true,
                          let address = Self.address(of: url) else { return nil }
                    let label = facts.volumeLocalizedName ?? url.lastPathComponent
                    return VideoDisc(name: Self.title(label), address: address, folder: url.path)
                }
            }
            show(found ?? [])
        }
    }

    func show(_ found: [VideoDisc]) {
        let gone = video.filter { !found.contains($0) }
        let new = found.filter { !video.contains($0) }
        guard !gone.isEmpty || !new.isEmpty else { return }
        video = found
        for disc in gone {
            if Player.shared.now?.path == disc.address { Player.shared.stop() }
        }
        list()
        gone.forEach { leave($0.page) }
        if let disc = new.first, !isFirstLook, NSApp.isActive, RootViewController.current?.isShowingPlayer == false { RootViewController.current?.go(.custom(Self.page(of: disc))) }
        isFirstLook = false
    }

    private var isFirstLook = true

    /// `THE_LONG_FILM` is The Long Film.
    nonisolated static func title(_ label: String) -> String {
        guard !label.contains(where: \.isLowercase) else { return label }
        return label.split(whereSeparator: { $0 == "_" || $0 == " " }).map { $0.allSatisfy(\.isLetter) ? $0.capitalized : String($0) }.joined(separator: " ")
    }

    /// What plays the film in a folder or an image of a disc. Null when it is neither.
    nonisolated static func address(of url: URL) -> String? {
        if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return askCore("cd.inFolder", ["path": url.path]) as? String }
        return ["iso", "img"].contains(url.pathExtension.lowercased()) ? url.path : nil
    }

    private func leave(_ id: String) {
        if case .custom(let page) = RootViewController.current?.page, page.id == id { RootViewController.current?.go(.home, remember: false) }
    }

    private static func page(of disc: AudioDisc) -> CustomPage {
        CustomPage(id: disc.page, title: disc.title, symbol: "opticaldisc") { [device = disc.device] in CDPage(device) }
    }

    private static func page(of disc: VideoDisc) -> CustomPage {
        CustomPage(id: disc.page, title: disc.name, symbol: "opticaldisc.fill") { VideoDiscPage(disc) }
    }

    /// Set anew each time, as a page is the same one by its id even when its name is another.
    private func list() {
        let pages = audio.map(Self.page) + video.map(Self.page)
        if pages.map(\.title) != Places.discs.map(\.title) || pages != Places.discs {
            if pages == Places.discs { Places.discs = [] }
            Places.discs = pages
        }
        NotificationCenter.default.post(name: .discsChanged, object: nil)
    }

    // MARK: Opening and ejecting

    /// DVDs need a part that this libmpv was built without.
    static var playsDvds: Bool { (Player.shared.ready()?.call("get", ["name": "protocol-list"]) as? String ?? "").contains("dvd") }

    /// Says why a disc can't be played, where mpv's own words would not help.
    static func why(_ path: String) -> String? {
        let isDisc = path.hasPrefix("dvd:") || path.hasPrefix("bd:")
        guard isDisc || path.lowercased().hasSuffix(".iso") else { return nil }
        let isBluRay = path.hasPrefix("bd:")
        if !isBluRay, !playsDvds { return "Rise Player can’t play DVDs on the Mac yet. Blu-ray discs without copy protection do play." }
        return isBluRay ? "The disc may be copy-protected or damaged." : nil
    }

    func open() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = "Choose a disc, a disc image, or a folder with the files of a disc."
        panel.prompt = "Open"
        panel.directoryURL = video.first.map { URL(fileURLWithPath: $0.folder) }
        let done = { (answer: NSApplication.ModalResponse) in if answer == .OK, let url = panel.url { self.open(url) } }
        if let window = ToolWindows.main { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    func open(_ url: URL) {
        guard Self.address(of: url) != nil else {
            Notices.show("This isn’t a disc", "Choose a disc image, or a folder with a BDMV or VIDEO_TS folder in it.", symbol: "opticaldisc")
            return
        }
        Player.shared.open([url])
    }

    /// The disc whose page is open, or else the only one there is.
    var chosen: String? {
        let pages = Places.discs.map(\.id)
        if case .custom(let page) = RootViewController.current?.page, pages.contains(page.id) { return page.id }
        return pages.count == 1 ? pages[0] : nil
    }

    func eject(_ id: String) {
        guard !copying.contains(id) else {
            Notices.show("The CD is still being copied", "Eject it once that is done.", symbol: "opticaldisc")
            return
        }
        if let disc = audio.first(where: { $0.page == id }) {
            if let now = Player.shared.now?.path, disc.paths.contains(now) { Player.shared.stop() }
            Task {
                do { _ = try await away { try Core.call("cd.eject", ["device": disc.device]) } } catch {
                    Notices.show("Couldn’t eject the disc", error.localizedDescription, symbol: "eject")
                }
            }
        } else if let disc = video.first(where: { $0.page == id }) {
            if Player.shared.now?.path == disc.address { Player.shared.stop() }
            Task {
                do { try await away { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: disc.folder)) } } catch {
                    Notices.show("Couldn’t eject the disc", error.localizedDescription, symbol: "eject")
                }
            }
        }
    }

    // MARK: Copying

    /// Asks where to, and copies these tracks of a CD, or all of them.
    func copy(_ disc: AudioDisc, _ numbers: [Int]? = nil) {
        guard let window = ToolWindows.main else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = Library.shared.folders.first.map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        let format = Self.formatName
        panel.message = "“\(disc.title)” is copied as \(format) into a folder of its own here."
        panel.prompt = "Copy CD"
        panel.beginSheetModal(for: window) { answer in
            if answer == .OK, let url = panel.url { self.copy(disc, numbers, into: url.path) }
        }
    }

    static var formatName: String {
        let settings = Settings.shared, name = settings.string("Cd.Rip.Format")
        let isLossless = (askCore("cd.format", ["name": name]) as? JSON)?["isLossless"] as? Bool ?? false
        return isLossless ? "\(name) (lossless)" : "\(name) at \(settings.int("Cd.Rip.Bitrate")) kbps"
    }

    @discardableResult
    func copy(_ disc: AudioDisc, _ numbers: [Int]?, into place: String) -> Task<Bool, Never> {
        let name = { (text: String) in
            let clean = text.map { "/:\\".contains($0) ? "-" : $0 }
            let trimmed = String(clean).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return trimmed.isEmpty ? "Unknown" : String(trimmed.prefix(100))
        }
        let tracks = disc.tracks.filter { numbers?.contains($0.number) ?? true }
        let folder = Self.free([name(disc.artist), name(disc.title)].reduce(place) { ($0 as NSString).appendingPathComponent($1) }, for: tracks.map(\.number))
        let settings = Settings.shared
        let request: JSON = ["folder": folder, "format": settings.string("Cd.Rip.Format"), "kbps": settings.int("Cd.Rip.Bitrate"), "title": disc.title, "artist": disc.artist,
                             "genre": disc.genre, "year": disc.year, "tracks": tracks.map { ["number": $0.number, "title": $0.title, "artist": $0.artist, "path": $0.path] as JSON }]
        let job = Activity.shared.start("Copying “\(disc.title)”", symbol: "opticaldisc")
        job.tell("Preparing to copy…", nil)
        copying.insert(disc.page)
        // A drive can't play one track while it copies another.
        if let now = Player.shared.now?.path, disc.paths.contains(now) { Player.shared.stop() }
        return Task {
            defer { copying.remove(disc.page) }
            do {
                try await away { try Self.rip(request, disc.cover ?? Data()) { at, percent in
                    let track = tracks[min(at, tracks.count - 1)]
                    job.tell("Copying track \(at + 1) of \(tracks.count): \(track.title)", percent)
                    return !job.isStopped
                } }
                job.finish("CD copied", reveal: [folder])
                let url = URL(fileURLWithPath: folder)
                if Library.shared.folders.contains(where: { folder == $0 || folder.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) { Library.shared.scan() } else { Library.shared.add([url]) }
                return true
            } catch {
                if (error as? CoreError)?.isCancelled == true {
                    job.finish("Cancelled. The tracks that were done stay.")
                    Library.shared.scan()
                } else { job.fail(error.localizedDescription) }
                return false
            }
        }
    }

    /// The folder, or one with a number after its name when these tracks are there already: a CD without names is not to take
    /// the place of another one.
    nonisolated static func free(_ folder: String, for tracks: [Int]) -> String {
        let starts = tracks.map { String(format: "%02d - ", $0) }
        var free = folder, number = 2
        while let there = try? FileManager.default.contentsOfDirectory(atPath: free), there.contains(where: { file in starts.contains(where: file.hasPrefix) }) {
            free = "\(folder) \(number)"
            number += 1
        }
        return free
    }

    private nonisolated static func rip(_ request: JSON, _ cover: Data, progress: @escaping (Int, Double) -> Bool) throws {
        guard let library = Engine.libraryPath else { throw CoreError(status: 2, message: "A part of Rise Player is missing. Install the app again.") }
        final class Told { let progress: (Int, Double) -> Bool; init(_ progress: @escaping (Int, Double) -> Bool) { self.progress = progress } }
        let told = Told(progress)
        try withExtendedLifetime(told) {
            try cover.withUnsafeBytes { bytes in
                try Core.check(rise_rip(library, Core.text(request), bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, { context, track, percent in
                    Unmanaged<Told>.fromOpaque(context!).takeUnretainedValue().progress(track, percent)
                }, Unmanaged.passUnretained(told).toOpaque()))
            }
        }
    }
}

extension Notification.Name {
    /// A disc came, went, or got its names.
    static let discsChanged = Notification.Name("RiseDiscsChanged")
}

/// The songs of the CD in a drive.
final class CDPage: SongListPage {
    private let device: String
    private var hero: HeroView!
    private var follow: Set<AnyCancellable> = []
    override var topInset: CGFloat { 0 }

    init(_ device: String) {
        self.device = device
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    private var disc: AudioDisc? { Discs.shared.audio.first { $0.device == device } }

    override func loadView() {
        hero = HeroView(round: false, symbol: "opticaldisc", buttons: [
            commandButton("Play", "play.fill", primary: true) { [weak self] in Player.shared.play(self?.paths ?? []) },
            commandButton("Shuffle", "shuffle") { [weak self] in Player.shared.play(self?.paths ?? [], shuffled: true) },
            commandButton("Copy CD…", "square.and.arrow.down") { [weak self] in if let disc = self?.disc { Discs.shared.copy(disc) } },
            commandButton("Eject", "eject") { [weak self] in if let disc = self?.disc { Discs.shared.eject(disc.page) } },
        ])
        isAlbum = true
        setHeader(hero, height: HeroView.height)
        super.loadView()
        StickyBar.attach(hero, to: scroll, in: view)
        hero.fade(into: .windowBackgroundColor)
        table.makeMenu = { [weak self] in self?.menu() }
        NotificationCenter.default.publisher(for: .discsChanged).sink { [weak self] _ in self?.reload() }.store(in: &follow)
    }

    override func reload() {
        guard let disc else { return }
        let length = disc.tracks.reduce(0) { $0 + $1.durationMs }
        hero.set(title: disc.title, link: disc.artist, details: ["Audio CD", disc.year > 0 ? String(disc.year) : nil, disc.genre.isEmpty ? nil : disc.genre,
                                                                 Format.count(disc.tracks.count, "song"), Format.length(length)].compactMap { $0 }.joined(separator: " · "))
        // Shown anew, as the cover comes after the songs.
        hero.show(art: nil)
        hero.show(art: disc.paths.first)
        show(disc.songs, empty: EmptyView("opticaldisc", "Nothing to play", "This disc contains no audio tracks."))
    }

    /// What is on a disc is neither in the library nor in the Finder.
    private func menu() -> NSMenu? {
        let row = table.clickedRow - 1
        guard songs.indices.contains(row), let disc else { return nil }
        let chosen = selected.contains(row) ? selected : [row]
        let paths = chosen.compactMap { songs[$0].paths.first }
        return NSMenu([
            ActionItem("Play", "play") { [weak self] in chosen.count == 1 ? self?.play(from: row) : Player.shared.play(paths) },
            ActionItem("Play Next", "text.line.first.and.arrowtriangle.forward") { Player.shared.enqueue(paths, next: true) },
            ActionItem("Add to Queue", "text.badge.plus") { Player.shared.enqueue(paths, next: false) }, .separator(),
            ActionItem("Copy to Mac…", "square.and.arrow.down") { Discs.shared.copy(disc, chosen.map { disc.tracks[$0].number }) },
        ])
    }

    override func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? { nil }
}

/// A film on a disc. Its titles are known once it plays.
final class VideoDiscPage: PageViewController {
    private let disc: VideoDisc

    init(_ disc: VideoDisc) {
        self.disc = disc
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let canPlay = disc.isBluRay || Discs.playsDvds
        let play = commandButton("Play", "play.fill", primary: true) { [disc] in Player.shared.play([disc.address]) }
        play.isEnabled = canPlay
        let words = canPlay ? (disc.isBluRay ? "Blu-ray disc" : "DVD") : Discs.why(disc.address) ?? ""
        let empty = EmptyView("opticaldisc", disc.name, words)
        let buttons = stack(.horizontal, 8, [play, commandButton("Show in Finder", "folder") { [disc] in NSWorkspace.shared.open(URL(fileURLWithPath: disc.folder)) },
                                             commandButton("Eject", "eject") { [disc] in Discs.shared.eject(disc.page) }])
        view = NSView()
        view.add(empty, buttons)
        activate(empty.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), empty.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 empty.topAnchor.constraint(equalTo: view.topAnchor), empty.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -60),
                 buttons.centerXAnchor.constraint(equalTo: empty.centerXAnchor), buttons.topAnchor.constraint(equalTo: empty.centerYAnchor, constant: 100))
    }
}

/// What a disc can do while it plays: its titles, and its menu, which takes keys and the pointer.
@MainActor
final class DiscControls {
    static let shared = DiscControls()

    struct Title { var number: Int; var durationMs: Int64 }
    struct Status { var titles: [Title]; var title: Int?; var inMenu: Bool; var hasMenu: Bool }

    private var monitor: Any?
    private var follow: AnyCancellable?
    private var known: (at: Date, inMenu: Bool) = (.distantPast, false)

    func start() {
        follow = Player.shared.$now.map { $0.map { Core.source(of: $0.path).disc && !$0.path.hasPrefix("cdda") } ?? false }.removeDuplicates().sink { [weak self] isDisc in
            self?.listen(isDisc)
        }
    }

    private func listen(_ isDisc: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = isDisc ? NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .mouseMoved]) { [weak self] event in
            guard let self else { return event }
            return took(event) ? nil : event
        } : nil
    }

    var status: Status? {
        guard let disc = Player.shared.engine?.call("disc") as? JSON else { return nil }
        let titles = (disc["titles"] as? [JSON] ?? []).map { Title(number: ($0["number"] as? NSNumber)?.intValue ?? 0, durationMs: ($0["durationMs"] as? NSNumber)?.int64Value ?? 0) }
        return Status(titles: titles, title: (disc["title"] as? NSNumber)?.intValue, inMenu: disc["inMenu"] as? Bool ?? false, hasMenu: disc["hasMenu"] as? Bool ?? false)
    }

    /// Asked for at most a few times a second, as the pointer moves often.
    private var isInMenu: Bool {
        if Date().timeIntervalSince(known.at) > 0.25 { known = (Date(), status?.inMenu ?? false) }
        return known.inMenu
    }

    private func took(_ event: NSEvent) -> Bool {
        guard RootViewController.current?.isShowingPlayer == true, event.window === ToolWindows.main, isInMenu else { return false }
        if event.type == .keyDown {
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  let key = [123: "left", 124: "right", 125: "down", 126: "up", 36: "select", 76: "select", 51: "prev"][Int(event.keyCode)] else { return false }
            Player.shared.engine?.call("pressInDiscMenu", ["key": key])
            return true
        }
        guard let content = event.window?.contentView, let picture = Self.video(in: content) else { return false }
        let at = picture.convert(event.locationInWindow, from: nil)
        guard picture.bounds.contains(at) else { return false }
        // The controls over the picture keep their clicks.
        if event.type == .leftMouseDown, content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? .zero) is NSControl { return false }
        let y = picture.isFlipped ? at.y : picture.bounds.height - at.y
        Player.shared.engine?.call("pointInDiscMenu", ["x": at.x / picture.bounds.width, "y": y / picture.bounds.height, "click": event.type == .leftMouseDown])
        return event.type == .leftMouseDown
    }

    private static func video(in view: NSView) -> VideoView? {
        if let found = view as? VideoView { return found }
        for inside in view.subviews where !inside.isHidden { if let found = video(in: inside) { return found } }
        return nil
    }

    var menu: [NSMenuItem] {
        guard let now = Player.shared.now, Core.source(of: now.path).disc, let status, !status.titles.isEmpty || status.hasMenu else { return [] }
        var items: [NSMenuItem] = []
        if status.hasMenu {
            let item = ActionItem("Disc Menu", "list.bullet.rectangle", on: status.inMenu) { Player.shared.engine?.call("openDiscMenu") }
            items.append(item)
        }
        if status.titles.count > 1 {
            items.append(submenu("Titles", "film.stack", status.titles.map { title in
                ActionItem("Title \(title.number)  \(Format.time(title.durationMs))", on: title.number == status.title) { Player.shared.engine?.call("playTitle", ["number": title.number]) }
            }))
        }
        return items
    }
}
