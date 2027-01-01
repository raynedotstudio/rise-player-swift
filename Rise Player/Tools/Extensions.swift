import AppKit
import Combine
import UniformTypeIdentifiers

/// Extensions of Rise Player's own kind, .rmpx packages. The core only takes those that Rise signed. Those
/// made for this kind of Mac are loaded; those of the Windows app need Windows to run.
@MainActor
final class Extensions {
    static let shared = Extensions()

    struct Installed { var id: String; var name: String; var version: String; var runtime: String; var icon: String?; var isRunning: Bool }

    /// One that was loaded. It stays until the app ends, as its code can't be taken out safely.
    private final class Running: @unchecked Sendable {
        let id: String
        var handle: OpaquePointer?
        var events: Set<String> = []
        /// What it may be asked for.
        var handles: Set<String> = []
        var isGone = false
        /// It came with the app.
        var isOwn = false
        init(_ id: String) { self.id = id }
    }

    /// One that the catalogue has.
    struct Offer { var url: String; var listing: Installed }

    private struct Item { var owner: Running; var title: String; var command: String }

    private let host: JSON = ["root": Folders.state + "/Extensions"]
    private var running: [Running] = []
    private var items: [Item] = []
    private var follow: Set<AnyCancellable> = []
    /// What came back from those that were asked just now.
    private var answers: [UInt64: Any] = [:]
    private var attached: [String: AnyObject] = [:]
    private var last: UInt64 = 0
    private var ejectable: Set<String> = []
    private let pictures = ExtensionPictures(), activities = ExtensionActivities()
    /// The panels with lyrics that are open, and how each is closed.
    private var panels: [(panel: () -> NSViewController?, close: () -> Void)] = []

    private func store(_ method: String, _ args: JSON = [:]) throws -> Any? {
        let answer = Core.object(try Core.call(method, args.merging(["host": host]) { a, _ in a })) as? JSON
        for line in answer?["log"] as? [String] ?? [] { NSLog("Extensions: %@", line) }
        return answer?["value"].flatMap { $0 is NSNull ? nil : $0 }
    }

    var installed: [Installed] {
        ((try? store("extensions.installed")) as? [JSON] ?? []).map(read)
    }

    private func read(_ one: JSON) -> Installed {
        let id = one["id"] as? String ?? ""
        return Installed(id: id, name: one["name"] as? String ?? id, version: one["version"] as? String ?? "", runtime: one["runtime"] as? String ?? "",
                         icon: one["icon"] as? String, isRunning: running.contains { $0.id == id && !$0.isGone })
    }

    /// Without a folder of extensions there is nothing to look through. Those that came with the app are only for who
    /// has not installed another version.
    func start() {
        if FileManager.default.fileExists(atPath: host["root"] as? String ?? "") {
            _ = try? store("extensions.begin")
            for one in (try? store("extensions.start")) as? [JSON] ?? [] {
                if let id = one["id"] as? String, let prepared = one["prepared"] as? JSON { load(id, prepared) }
            }
        }
        let own = own.filter { one in !running.contains { $0.id == one.listing.id } }
        guard !own.isEmpty else { return }
        let taken = Set(installed.filter { $0.runtime == "native" }.map(\.id))
        for one in own where !taken.contains(one.listing.id) {
            guard let data = (try? store("extensions.dataFolder", ["id": one.listing.id])) as? String else { continue }
            do { try load(one.listing.id, path: one.library, data: data, isOwn: true) } catch { NSLog("The extension %@ did not start: %@", one.listing.id, error.localizedDescription) }
        }
    }

    /// Those in the app itself, which whoever signed it vouches for. Most builds have none.
    private var own: [(listing: Installed, library: String)] {
        guard let root = Bundle.main.resourcePath.map({ $0 + "/Extensions" }), let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        return names.sorted().compactMap { name in
            let folder = root + "/" + name
            guard let data = FileManager.default.contents(atPath: folder + "/manifest.json"), let manifest = Core.object(data) as? JSON, let id = manifest["id"] as? String,
                  let entry = ((manifest["platforms"] as? JSON)?["osx"] as? JSON)?["entry"] as? String else { return nil }
            return (Installed(id: id, name: manifest["name"] as? String ?? id, version: manifest["version"] as? String ?? "", runtime: "native", icon: folder + "/icon.png",
                              isRunning: running.contains { $0.id == id && $0.isOwn }), folder + "/" + entry)
        }
    }

    /// Those that came with the app and run.
    var included: [Installed] { own.map(\.listing).filter(\.isRunning) }

    private func load(_ id: String, _ prepared: JSON) {
        guard prepared["runtime"] as? String == "native", let folder = prepared["folder"] as? String, let entry = prepared["entry"] as? String,
              let data = (try? store("extensions.dataFolder", ["id": id])) as? String else { return }
        do { try load(id, path: (folder as NSString).appendingPathComponent(entry), data: data) } catch {
            NSLog("The extension %@ did not start: %@", id, error.localizedDescription)
        }
    }

    func load(_ id: String, path: String, data: String, isOwn: Bool = false) throws {
        let one = Running(id)
        one.isOwn = isOwn
        try Core.check(rise_native_extension_load(path, data, { context, asked, name, json, token in
            guard let context else { return }
            let one = Unmanaged<Running>.fromOpaque(context).takeUnretainedValue()
            let said = (Int(asked), name.map { String(cString: $0) } ?? "", json.map { String(cString: $0) })
            // It asks from any thread, and even while it is being started. What it hands over is only there during the call.
            if Thread.isMainThread { return MainActor.assumeIsolated { Extensions.shared.asked(one, said.0, said.1, said.2, token) } }
            guard said.0 != 6, said.0 != 7 else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { Extensions.shared.asked(one, said.0, said.1, said.2, token) } }
        }, Unmanaged.passRetained(one).toOpaque(), &one.handle))
        // It may have said what it handles by the time it turns out that it does not start.
        running.append(one)
        do { try Core.check(rise_native_extension_start(one.handle)) } catch {
            running.removeAll { $0 === one }
            throw error
        }
        listen()
        changed()
    }

    private func listen() {
        guard follow.isEmpty else { return }
        let player = Player.shared
        player.$now.sink { now in MainActor.assumeIsolated { Extensions.shared.tell(now) } }.store(in: &follow)
        // All of them are as they will be by the next turn of the loop.
        player.$isPlaying.map { _ in }.merge(with: player.$isBusy.map { _ in }, player.$duration.map { _ in }, player.$accent.map { _ in })
            .receive(on: RunLoop.main).sink { _ in MainActor.assumeIsolated { Extensions.shared.tellState() } }.store(in: &follow)
    }

    /// What extensions bring shows up, or goes away, wherever it has a place.
    private func changed() {
        let centre = NotificationCenter.default
        centre.post(name: .extensionsChanged, object: nil)
        for key in ["Player.TransportLayout", "Player.VisualiserMode"] { centre.post(name: .settingChanged, object: key) }
    }

    /// Tells those that want to hear of it.
    private func tell(_ event: String, _ payload: JSON, only: Running? = nil) {
        for one in running where one.events.contains(event) && !one.isGone && (only == nil || only === one) { _ = rise_native_extension_deliver(one.handle, event, Core.text(payload)) }
    }

    private func tellState(only: Running? = nil) {
        let player = Player.shared
        tell("player.state", ["isPlaying": player.isPlaying, "isBusy": player.isBusy, "durationMs": player.duration, "accent": player.accent?.hex ?? NSNull()], only: only)
    }

    // MARK: What they bring

    /// What the app has a place for, by the request that makes it.
    enum Part: String {
        case lyrics = "lyrics.panel", lyricsMenu = "lyrics.menu", lyricsText = "lyrics.text", visualiser = "visualiser.view", tags = "amm.open", devicePage = "devices.page"
    }

    func has(_ part: Part) -> Bool { has(part.rawValue) }
    func has(_ name: String) -> Bool { owner(name) != nil }
    private func owner(_ name: String) -> Running? { running.last { $0.handles.contains(name) && !$0.isGone } }

    /// Asks for something that is at hand, and nil when nobody has it.
    @discardableResult
    func ask(_ name: String, _ args: JSON = [:]) -> Any? {
        guard let owner = owner(name) else { return nil }
        last += 1
        let token = last
        _ = rise_native_extension_invoke(owner.handle, name, Core.text(args), token)
        return answers.removeValue(forKey: token)
    }

    /// The same for a view, a menu or another object.
    func make(_ part: Part, _ args: JSON = [:]) -> AnyObject? { make(part.rawValue, args) }

    private func make(_ name: String, _ args: JSON = [:]) -> AnyObject? {
        ask(name, args)
        return attached.removeValue(forKey: name)
    }

    func lyrics(isCompact: Bool, close: @escaping () -> Void) -> NSViewController {
        guard let made = make(.lyrics, ["isCompact": isCompact, "canPin": !isCompact]) as? NSViewController else { return NSViewController() }
        panels.removeAll { $0.panel() == nil }
        panels.append(({ [weak made] in made }, close))
        return made
    }

    func settings(_ name: String) -> [SettingsGroup] {
        (make(name) as? [RiseSettingsGroup] ?? []).map { group in
            SettingsGroup(group.title, note: group.note, group.rows.map { row in
                var made = SettingsRow(title: row.title, details: row.details, keys: row.keys, words: row.words, isWide: row.isWide) {
                    let control = row.makeControl()
                    return (control.view, { control.sync() })
                }
                made.isEnabled = { row.isEnabled }
                made.isShown = { row.isShown }
                return made
            })
        }
    }

    func canEject(_ page: CustomPage) -> Bool { ejectable.contains(page.id) }

    /// The places of an extension in the sidebar: devices that are plugged in.
    private func show(pages found: [JSON]) {
        let pages = found.compactMap { one -> CustomPage? in
            guard let id = one["id"] as? String else { return nil }
            return CustomPage(id: id, title: one["title"] as? String ?? "", symbol: one["symbol"] as? String ?? "externaldrive") {
                Extensions.shared.make(.devicePage, ["page": id]) as? PageViewController ?? PageViewController()
            }
        }
        ejectable = Set(found.filter { $0["canEject"] as? Bool == true }.compactMap { $0["id"] as? String })
        let gone = Places.devices.filter { !pages.contains($0) }
        // Pages are told apart by their ids only, so another name needs the list made anew.
        if pages == Places.devices { Places.devices = [] }
        Places.devices = pages
        if case .custom(let page) = RootViewController.current?.page, gone.contains(page) { RootViewController.current?.go(.home, remember: false) }
    }

    private func tell(_ now: NowPlaying?) {
        let media: JSON = ["path": now?.path ?? "", "title": now?.title ?? "", "artist": now?.artist ?? "", "album": now?.album ?? "", "isVideo": now?.isVideo ?? false]
        tell("player.currentMedia", media)
    }

    private func asked(_ one: Running, _ kind: Int, _ name: String, _ json: String?, _ token: UInt64) {
        guard !one.isGone else { return }
        let payload = json.flatMap { Core.object(Data($0.utf8)) }
        switch kind {
        case 0: _ = act(name, payload)
        case 1:
            one.events.insert(name)
            // It can't be told anything before it has started.
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if name == "player.currentMedia", Player.shared.now != nil { self.tell(Player.shared.now) }
                if name == "player.state" { self.tellState(only: one) }
            } }
        case 2: one.handles.insert(name)
        case 5: if let payload, !(payload is NSNull) { answers[token] = payload }
        case 6: attached[name] = UnsafeRawPointer(bitPattern: UInt(token)).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
        case 7: UnsafeMutablePointer<UnsafeMutableRawPointer?>(bitPattern: UInt(token))?.pointee = give(name)
        case 3:
            if let answer = ExtensionServices.now[name] { _ = rise_native_extension_reply(one.handle, token, Core.text(answer(payload as? JSON ?? [:]) ?? NSNull())) }
            else if act(name, payload) { _ = rise_native_extension_reply(one.handle, token, nil) } else { answer(one, name, payload, token) }
        case 4:
            guard let item = payload as? JSON, let title = item["title"] as? String, let command = item["command"] as? String else { return }
            items.append(Item(owner: one, title: title, command: command))
        default: break
        }
    }

    /// Something of the app's that is no JSON. Only the list of songs is for the one who asks to keep.
    private func give(_ name: String) -> UnsafeMutableRawPointer? {
        let lend = { (object: AnyObject?) in object.map { Unmanaged.passUnretained($0).toOpaque() } }
        switch name {
        case "core.settings": return UnsafeMutableRawPointer(Settings.shared.handle)
        case "core.lyricsClock": return Player.shared.clock.handle.map { UnsafeMutableRawPointer($0) }
        case "player.activities": return lend(activities)
        case "player.pictures": return lend(pictures)
        case "player.window": return lend(ToolWindows.main)
        case "player.frontWindow":
            let settings = SettingsWindow.window.flatMap { $0.isKeyWindow ? $0 : nil }
            return lend(settings ?? PopOut.shared.window ?? ToolWindows.main)
        case "player.songList": return Unmanaged.passRetained(ExtensionList()).toOpaque()
        default: return nil
        }
    }

    func closePanel() { (panels.last { $0.panel()?.viewIfLoaded?.window != nil })?.close() }
    func setPages(_ args: JSON) { show(pages: args["pages"] as? [JSON] ?? []) }

    /// One of the core's functions that are open to extensions. It may read a file.
    private func answer(_ one: Running, _ name: String, _ payload: Any?, _ token: UInt64) {
        Task {
            let asked = payload as? JSON ?? [:]
            if let later = ExtensionServices.later[name] {
                let found = await later(asked)
                _ = rise_native_extension_reply(one.handle, token, found.map(Core.text))
                return
            }
            let found = try? await away { () -> String? in
                guard name == "core.call" else { return nil }
                let args: JSON = ["method": asked["method"] ?? "", "args": asked["args"] ?? NSNull()]
                return (try? Core.call("extensions.call", args, body: Data((asked["body"] as? String ?? "").utf8))).map { String(decoding: $0, as: UTF8.self) }
            }
            _ = rise_native_extension_reply(one.handle, token, found ?? nil)
        }
    }

    /// Does what an extension asks of the player. False when it is not for the player.
    private func act(_ name: String, _ payload: Any?) -> Bool {
        guard let action = askCore("extensions.action", ["name": name, "payload": payload ?? NSNull()]) as? JSON else { return false }
        let player = Player.shared, paths = action["paths"] as? [String] ?? []
        switch action["do"] as? String {
        case "seek": player.seek(to: (action["positionMs"] as? NSNumber)?.int64Value ?? 0)
        case "pickFiles": Actions.open()
        case "pickFolders": Actions.addFolder()
        case "openSettings": SettingsWindow.show()
        case "open": paths.contains { $0.contains("://") } ? player.play(paths) : player.open(paths.map { URL(fileURLWithPath: $0) })
        case "queue": player.play(paths, at: min(max((action["startIndex"] as? NSNumber)?.intValue ?? 0, 0), max(paths.count - 1, 0)))
        case "shuffle": player.play(paths, shuffled: true)
        case "write": player.engine?.call("letGo", ["paths": paths])
        case "closeUnder": if let now = player.now?.path, let root = action["root"] as? String, now.hasPrefix(root) { player.stop() }
        case "showPerson": if let name = action["name"] as? String { RootViewController.current?.go(.artist(name)) }
        case "showNotice": Notices.show(action["message"] as? String ?? "", "", symbol: "puzzlepiece.extension")
        default: return false
        }
        return true
    }

    var menu: [NSMenuItem] {
        let mine = items.filter { !$0.owner.isGone }
        guard !mine.isEmpty else { return [] }
        return [submenu("Extensions", nil, mine.map { item in
            ActionItem(item.title) { _ = rise_native_extension_invoke(item.owner.handle, item.command, nil, 0) }
        })]
    }

    // MARK: Installing

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rmpx")].compactMap { $0 }
        panel.prompt = "Choose"
        let done = { (answer: NSApplication.ModalResponse) in
            // The panel has to be gone before the question comes.
            if answer == .OK, let url = panel.url { DispatchQueue.main.async { self.offer(url.path) } }
        }
        if let window = NSApp.keyWindow ?? ToolWindows.main { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    func offer(_ path: String) {
        guard let one = ((try? store("extensions.read", ["path": path])) as? JSON).map(read) else { return tell("This isn’t an extension", "Choose an extension for Rise Player, which ends in .rmpx.") }
        guard one.runtime == "native" else { return tell("“\(one.name)” needs Windows", "Extensions that were made for the Windows app can’t run on a Mac.") }
        let alert = NSAlert()
        alert.messageText = "Install “\(one.name)” \(shownVersion(one.version))?"
        alert.informativeText = "An extension can do anything that Rise Player can, such as read and change your files. Only install it if you trust who made it."
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")
        show(alert) { if $0 == .alertFirstButtonReturn { self.install(path) } }
    }

    func install(_ path: String) {
        do {
            guard let one = (try store("extensions.install", ["path": path]) as? JSON).map(read) else { return }
            try begin(one)
        } catch { tell("The extension couldn’t be installed", error.localizedDescription) }
        changed()
    }

    /// Starts one that was just put in place, unless an earlier version of it is running.
    private func begin(_ one: Installed) throws {
        if one.isRunning { return tell("“\(one.name)” was updated", "The new version starts the next time you open Rise Player.") }
        if let prepared = try store("extensions.prepare", ["id": one.id]) as? JSON { load(one.id, prepared) }
    }

    // MARK: The catalogue

    /// Those for a Mac that are newer than what is installed, and those that are not installed at all.
    func offers(withMissing: Bool) async -> [Offer] {
        guard Streaming.isOnline, let data = try? await Streaming.shared.ask("newerExtensions", ["host": host, "withMissing": withMissing]) else { return [] }
        return (Core.object(data) as? [JSON] ?? []).compactMap { one in (one["url"] as? String).map { Offer(url: $0, listing: read(one)) } }.filter { $0.listing.runtime == "native" }
    }

    /// Only asked with something installed, as reading the catalogue downloads each package in it.
    func lookForUpdates() async {
        guard !installed.isEmpty else { return }
        let found = await offers(withMissing: false)
        guard !found.isEmpty else { return }
        Notices.show("Extension updates available", found.map(\.listing.name).joined(separator: ", "), symbol: "puzzlepiece.extension", action: "Show") { ExtensionCatalogue.show() }
    }

    func install(_ offer: Offer) async -> Bool {
        do {
            let data = try await Streaming.shared.ask("installExtension", ["host": host, "url": offer.url])
            if let one = (Core.object(data) as? JSON).map(read) { try begin(one) }
        } catch {
            tell("The extension couldn’t be installed", error.localizedDescription)
            return false
        }
        changed()
        return true
    }

    func remove(_ one: Installed) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(one.name)”?"
        alert.informativeText = "You can install it again from its file."
        alert.addDestructiveButton("Remove")
        alert.addButton(withTitle: "Cancel")
        show(alert) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            do { _ = try self.store("extensions.remove", ["id": one.id]) } catch { return self.tell("The extension couldn’t be removed", error.localizedDescription) }
            self.running.filter { $0.id == one.id }.forEach {
                $0.isGone = true
                if $0.handles.contains(Part.devicePage.rawValue) { self.show(pages: []) }
            }
            self.changed()
        }
    }

    private func tell(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        show(alert) { _ in }
    }

    private func show(_ alert: NSAlert, then: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow ?? ToolWindows.main { alert.beginSheetModal(for: window, completionHandler: then) } else { then(alert.runModal()) }
    }
}

final class ExtensionsView: ToolList {
    init() {
        let add = ActionButton(title: "Install from File…", image: nil) { Extensions.shared.choose() }
        add.bezelStyle = .push
        let browse = ActionButton(title: "Browse Extensions…", image: nil) { ExtensionCatalogue.show() }
        browse.bezelStyle = .push
        super.init(.extensionsChanged, buttons: [browse, add], hint: "Lyrics, visualisers, editing info and tags, converting, and devices all come as extensions. They end in .rmpx and are signed by Rise.")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var nothing: String { "No extensions" }
    override func take(_ files: [String]) { if let first = files.first { Extensions.shared.offer(first) } }

    override var rows: [Row] {
        Extensions.shared.included.map { one in
            Row(picture: one.icon.flatMap(NSImage.init(contentsOfFile:)) ?? symbol("puzzlepiece.extension", 16), title: one.name, detail: "Version \(shownVersion(one.version)), included with this copy of Rise Player", remove: nil)
        } + Extensions.shared.installed.map { one in
            let state = one.runtime != "native" ? "Needs Windows" : one.isRunning ? "Version \(shownVersion(one.version))" : "Version \(shownVersion(one.version)), not running"
            return Row(picture: one.icon.flatMap(NSImage.init(contentsOfFile:)) ?? symbol("puzzlepiece.extension", 16), title: one.name, detail: state) { Extensions.shared.remove(one) }
        }
    }
}
