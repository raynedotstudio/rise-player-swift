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
        var isGone = false
        init(_ id: String) { self.id = id }
    }

    private struct Item { var owner: Running; var title: String; var command: String }

    private let host: JSON = ["root": Folders.state + "/Extensions"]
    private var running: [Running] = []
    private var items: [Item] = []
    private var follow: AnyCancellable?

    private func ask(_ method: String, _ args: JSON = [:]) throws -> Any? {
        let answer = Core.object(try Core.call(method, args.merging(["host": host]) { a, _ in a })) as? JSON
        for line in answer?["log"] as? [String] ?? [] { NSLog("Extensions: %@", line) }
        return answer?["value"].flatMap { $0 is NSNull ? nil : $0 }
    }

    var installed: [Installed] {
        ((try? ask("extensions.installed")) as? [JSON] ?? []).map(read)
    }

    private func read(_ one: JSON) -> Installed {
        let id = one["id"] as? String ?? ""
        return Installed(id: id, name: one["name"] as? String ?? id, version: one["version"] as? String ?? "", runtime: one["runtime"] as? String ?? "",
                         icon: one["icon"] as? String, isRunning: running.contains { $0.id == id && !$0.isGone })
    }

    /// Without a folder of extensions there is nothing to do, and nothing is done.
    func start() {
        guard FileManager.default.fileExists(atPath: host["root"] as? String ?? "") else { return }
        _ = try? ask("extensions.begin")
        for one in (try? ask("extensions.start")) as? [JSON] ?? [] {
            if let id = one["id"] as? String, let prepared = one["prepared"] as? JSON { load(id, prepared) }
        }
    }

    private func load(_ id: String, _ prepared: JSON) {
        guard prepared["runtime"] as? String == "native", let folder = prepared["folder"] as? String, let entry = prepared["entry"] as? String,
              let data = (try? ask("extensions.dataFolder", ["id": id])) as? String else { return }
        do { try load(id, path: (folder as NSString).appendingPathComponent(entry), data: data) } catch {
            NSLog("The extension %@ did not start: %@", id, error.localizedDescription)
        }
    }

    func load(_ id: String, path: String, data: String) throws {
        let one = Running(id)
        try Core.check(rise_native_extension_load(path, data, { context, asked, name, json, token in
            guard let context else { return }
            let one = Unmanaged<Running>.fromOpaque(context).takeUnretainedValue()
            let said = (Int(asked), name.map { String(cString: $0) } ?? "", json.map { String(cString: $0) })
            // It asks from any thread, and even while it is being started.
            DispatchQueue.main.async { MainActor.assumeIsolated { Extensions.shared.asked(one, said.0, said.1, said.2, token) } }
        }, Unmanaged.passRetained(one).toOpaque(), &one.handle))
        try Core.check(rise_native_extension_start(one.handle))
        running.append(one)
        if follow == nil {
            follow = Player.shared.$now.sink { now in MainActor.assumeIsolated { Extensions.shared.tell(now) } }
        }
        NotificationCenter.default.post(name: .extensionsChanged, object: nil)
    }

    private func tell(_ now: NowPlaying?) {
        let media: JSON = ["path": now?.path ?? "", "title": now?.title ?? "", "artist": now?.artist ?? "", "album": now?.album ?? "", "isVideo": now?.isVideo ?? false]
        for one in running where one.events.contains("player.currentMedia") && !one.isGone { _ = rise_native_extension_deliver(one.handle, "player.currentMedia", Core.text(media)) }
    }

    private func asked(_ one: Running, _ kind: Int, _ name: String, _ json: String?, _ token: UInt64) {
        guard !one.isGone else { return }
        let payload = json.flatMap { Core.object(Data($0.utf8)) }
        switch kind {
        case 0: _ = act(name, payload)
        case 1:
            one.events.insert(name)
            if name == "player.currentMedia", Player.shared.now != nil { tell(Player.shared.now) }
        case 3:
            if act(name, payload) { _ = rise_native_extension_reply(one.handle, token, nil) } else { answer(one, name, payload, token) }
        case 4:
            guard let item = payload as? JSON, let title = item["title"] as? String, let command = item["command"] as? String else { return }
            items.append(Item(owner: one, title: title, command: command))
        default: break
        }
    }

    /// One of the core's functions that are open to extensions. It may read a file.
    private func answer(_ one: Running, _ name: String, _ payload: Any?, _ token: UInt64) {
        Task {
            let asked = payload as? JSON ?? [:]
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
        guard let one = ((try? ask("extensions.read", ["path": path])) as? JSON).map(read) else { return tell("This isn’t an extension", "Choose an extension for Rise Player, which ends in .rmpx.") }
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
            guard let one = (try ask("extensions.install", ["path": path]) as? JSON).map(read) else { return }
            if one.isRunning { return tell("“\(one.name)” was updated", "The new version starts the next time you open Rise Player.") }
            if let prepared = try ask("extensions.prepare", ["id": one.id]) as? JSON { load(one.id, prepared) }
        } catch { tell("The extension couldn’t be installed", error.localizedDescription) }
        NotificationCenter.default.post(name: .extensionsChanged, object: nil)
    }

    func remove(_ one: Installed) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(one.name)”?"
        alert.informativeText = "You can install it again from its file."
        alert.addDestructiveButton("Remove")
        alert.addButton(withTitle: "Cancel")
        show(alert) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            do { _ = try self.ask("extensions.remove", ["id": one.id]) } catch { return self.tell("The extension couldn’t be removed", error.localizedDescription) }
            self.running.filter { $0.id == one.id }.forEach { $0.isGone = true }
            NotificationCenter.default.post(name: .extensionsChanged, object: nil)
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
        let add = ActionButton(title: "Install Extension…", image: nil) { Extensions.shared.choose() }
        add.bezelStyle = .push
        super.init(.extensionsChanged, buttons: [add], hint: "Extensions for the Mac end in .rmpx and are signed by Rise. Those of the Windows app can’t run here; info and tags, converting and devices are part of Rise Player on the Mac.")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var nothing: String { "No extensions" }
    override func take(_ files: [String]) { if let first = files.first { Extensions.shared.offer(first) } }

    override var rows: [Row] {
        Extensions.shared.installed.map { one in
            let state = one.runtime != "native" ? "Needs Windows" : one.isRunning ? "Version \(shownVersion(one.version))" : "Version \(shownVersion(one.version)), not running"
            return Row(picture: one.icon.flatMap(NSImage.init(contentsOfFile:)) ?? symbol("puzzlepiece.extension", 16), title: one.name, detail: state) { Extensions.shared.remove(one) }
        }
    }
}
