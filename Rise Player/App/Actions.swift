import AppKit
import UniformTypeIdentifiers

extension NSAlert {
    /// For what takes something away. It is marked, and Return doesn't press it.
    @discardableResult
    func addDestructiveButton(_ title: String) -> NSButton {
        let button = addButton(withTitle: title)
        button.hasDestructiveAction = true
        button.keyEquivalent = ""
        return button
    }
}

/// What menus and pages can ask for, wherever they are.
@MainActor
enum Actions {
    /// Where a question goes: on a sheet that is open, as it would wait unseen behind it.
    static var window: NSWindow? {
        let main = RootViewController.current?.view.window
        return main?.attachedSheet ?? main
    }

    static func panel(_ prompt: String, folders: Bool, files: Bool, types: [UTType] = [], many: Bool = true, then: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folders
        panel.canChooseFiles = files
        panel.allowsMultipleSelection = many
        panel.allowedContentTypes = types
        panel.prompt = prompt
        let done = { (answer: NSApplication.ModalResponse) in if answer == .OK { then(panel.urls) } }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    static func choose(_ prompt: String, types: [UTType], then: @escaping (URL) -> Void) {
        panel(prompt, folders: false, files: true, types: types, many: false) { urls in if let url = urls.first { then(url) } }
    }

    static func open() { panel("Open", folders: true, files: true) { Player.shared.open($0) } }

    static func addFolder() {
        panel("Add", folders: true, files: false) { add(folders: $0) }
    }

    private static var adding: Any?

    /// Says that they are being read, and once more when they have been.
    static func add(folders urls: [URL]) {
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        let before = Library.shared.current()?.count ?? 0
        Library.shared.add(urls)
        Notices.show("Adding to your library", names, symbol: "folder.badge.plus")
        var hasBegun = false
        adding.map(NotificationCenter.default.removeObserver)
        adding = NotificationCenter.default.addObserver(forName: .libraryChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if Library.shared.isScanning { hasBegun = true }
                guard hasBegun, !Library.shared.isScanning else { return }
                adding.map(NotificationCenter.default.removeObserver)
                adding = nil
                Task {
                    let new = (await Library.shared.ask { $0.count } ?? 0) - before
                    Notices.show("Your library is ready", new > 0 ? "\(Format.count(new, "new item")) from \(names)" : "Nothing new was found in \(names).", symbol: "checkmark.circle")
                }
            }
        }
    }

    static func ask(_ title: String, _ message: String, value: String = "", placeholder: String, confirm: String, then: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        present(alert) { if !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { then(field.stringValue) } }
    }

    static func confirm(_ title: String, _ message: String, _ button: String, then: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addDestructiveButton(button)
        alert.addButton(withTitle: "Cancel")
        present(alert, then)
    }

    static func present(_ alert: NSAlert, _ then: @escaping () -> Void) {
        let done = { (answer: NSApplication.ModalResponse) in if answer == .alertFirstButtonReturn { then() } }
        if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    static func trying(_ what: String, _ work: () throws -> Void) {
        do { try work() } catch { Notices.show(what, error.localizedDescription, symbol: "exclamationmark.triangle") }
    }

    static func openAddress() {
        ask("Open Address", "Play a stream or a file from the internet.", placeholder: "https://", confirm: "Open") { text in
            if let problem = Player.shared.open(address: text) { Notices.show("Can’t open this", problem, symbol: "link") }
        }
    }

    static func save(_ name: String, then: @escaping (String) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        let done = { (answer: NSApplication.ModalResponse) in if answer == .OK, let path = panel.url?.path { then(path) } }
        if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    // MARK: Video

    static func addSubtitles() {
        let types = Core.formats.subtitle.compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        panel("Add", folders: false, files: true, types: types, many: false) { urls in
            if let path = urls.first?.path { load(subtitles: path) }
        }
    }

    /// Shows a file of subtitles with the video, and keeps them in it for who chose that.
    static func load(subtitles path: String) {
        Player.shared.add(track: path, of: "subtitles")
        guard Settings.shared.bool("Player.Subtitles.EmbedExternal"), let now = Player.shared.now, now.isVideo, now.path.hasPrefix("/"),
              !Core.source(of: now.path).disc else { return }
        let (video, title) = (now.path, now.title)
        Task {
            let problem = await Task.detached { () -> String? in
                do {
                    let known = Core.object(try Core.call("tracks.checkSubtitles", ["path": path])) as? JSON
                    let new: JSON = ["path": path, "language": known?["language"] as? String ?? "", "title": "", "isForced": known?["isForced"] as? Bool ?? false]
                    _ = try Core.call("tracks.editSubtitles", ["path": video, "remove": [Int](), "add": [new]])
                    return nil
                } catch { return (error as? CoreError)?.status == 3 ? "This kind of video can’t hold them. They still show while it plays." : error.localizedDescription }
            }.value
            if let problem { Notices.show("Couldn’t save the subtitles in the video", problem, symbol: "exclamationmark.triangle") }
            else { Notices.show("Subtitles saved in the video", title, symbol: "captions.bubble") }
        }
    }

    static func savePicture() {
        let name = (Player.shared.now?.title ?? "Snapshot") + ".png"
        save(name.replacingOccurrences(of: "/", with: "-")) { path in
            guard let engine = Player.shared.engine, engine.call("savePicture", ["file": path]) as? Bool != true else { return }
            let canWrite = FileManager.default.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
            let isKnown = ["png", "jpg", "jpeg", "webp"].contains((path as NSString).pathExtension.lowercased())
            Notices.show("Couldn’t save the snapshot", !isKnown ? "Its name should end in .png, .jpg or .webp." : canWrite ? "The disk may be full, or there is no picture yet." : "Nothing can be saved in this folder.", symbol: "exclamationmark.triangle")
        }
    }
}
