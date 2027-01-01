import AppKit
import UniformTypeIdentifiers

/// Scripts and plugins for mpv, which reads them from a folder of the app's as it starts.
@MainActor
enum Plugins {
    nonisolated static var folder: String { Folders.state + "/mpv/scripts" }
    /// What can run here: this libmpv knows Lua but no JavaScript, and a .dll or .so is for other systems.
    static let kinds = ["lua", "dylib"]

    static var all: [String] { askCore("files.plugins", ["folder": folder]) as? [String] ?? [] }

    static func choose(then: @escaping () -> Void = {}) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = kinds.compactMap { UTType(filenameExtension: $0) }
        panel.message = "Plugins can do anything that Rise Player can. Only add those that you trust."
        panel.prompt = "Add"
        let done = { (answer: NSApplication.ModalResponse) in
            guard answer == .OK else { return }
            add(panel.urls.map(\.path))
            then()
        }
        if let window = NSApp.keyWindow ?? ToolWindows.main { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
    }

    /// Adds files, and starts them at once when mpv runs. Gives those that are no plugins.
    @discardableResult
    static func add(_ files: [String]) -> [String] {
        let suited = files.filter { kinds.contains(($0 as NSString).pathExtension.lowercased()) }
        var refused = files.filter { !suited.contains($0) }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let answer = askCore("files.importPlugins", ["files": suited, "folder": folder]) as? [String: [String]] ?? [:]
        refused += answer["rejected"] ?? []
        for file in answer["imported"] ?? [] { Player.shared.engine?.call("loadPlugin", ["file": file]) }
        if !refused.isEmpty {
            Notices.show("These aren’t mpv plugins", refused.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "), symbol: "applescript")
        }
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
        return refused
    }

    static func remove(_ file: String) {
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: file), resultingItemURL: nil)
            if Player.shared.engine != nil { Notices.show("Plugin removed", "It stops the next time Rise Player starts.", symbol: "applescript") }
        } catch { Notices.show("Couldn’t remove the plugin", error.localizedDescription, symbol: "exclamationmark.triangle") }
        NotificationCenter.default.post(name: .pluginsChanged, object: nil)
    }

    static func openFolder() {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: folder))
    }
}

extension Notification.Name {
    static let pluginsChanged = Notification.Name("RisePluginsChanged")
    static let extensionsChanged = Notification.Name("RiseExtensionsChanged")
}

/// A list in the settings, of things that can be added and removed. It is as tall as what is in it.
class ToolList: NSView {
    struct Row { var picture: NSImage; var title: String; var detail: String; var remove: (() -> Void)? }

    private let box = FillView(.quaternarySystemFill, corners: 10)
    private let column = stack(.vertical, 0, [])

    init(_ note: Notification.Name, buttons: [NSButton], hint: String) {
        super.init(frame: .zero)
        let words = label(hint, 11, .regular, .secondaryLabelColor)
        words.maximumNumberOfLines = 3
        words.lineBreakMode = .byWordWrapping
        let row = stack(.horizontal, 8, buttons)
        box.add(column)
        column.fill(box)
        add(box, words, row)
        activate(box.topAnchor.constraint(equalTo: topAnchor), box.leadingAnchor.constraint(equalTo: leadingAnchor), box.trailingAnchor.constraint(equalTo: trailingAnchor),
                 words.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 8), words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                 row.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 10), row.leadingAnchor.constraint(equalTo: leadingAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor))
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: note, object: nil)
        registerForDraggedTypes([.fileURL])
        fill()
    }

    required init?(coder: NSCoder) { fatalError() }

    var rows: [Row] { [] }
    var nothing: String { "" }
    func take(_ files: [String]) {}

    @objc private func changed() { fill() }

    private func fill() {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let rows = rows
        let views = rows.isEmpty ? [empty()] : rows.map(line)
        for (index, view) in views.enumerated() {
            column.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            guard index > 0 else { continue }
            let edge = NSBox()
            edge.boxType = .separator
            view.add(edge)
            activate(edge.topAnchor.constraint(equalTo: view.topAnchor), edge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12), edge.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12))
        }
    }

    private func empty() -> NSView {
        let view = NSView(), words = label(nothing, 13, .regular, .secondaryLabelColor)
        view.add(words)
        view.size(nil, 44)
        activate(words.centerXAnchor.constraint(equalTo: view.centerXAnchor), words.centerYAnchor.constraint(equalTo: view.centerYAnchor))
        return view
    }

    private func line(_ row: Row) -> NSView {
        let view = NSView(), picture = NSImageView(image: row.picture)
        picture.contentTintColor = .secondaryLabelColor
        let detail = label(row.detail, 11, .regular, .secondaryLabelColor)
        detail.isHidden = row.detail.isEmpty
        let words = stack(.vertical, 1, [label(row.title), detail])
        let remove = IconButton("trash", "Remove \(row.title)", side: 28, points: 13, action: row.remove ?? {})
        remove.isHidden = row.remove == nil
        remove.refusesFirstResponder = false
        remove.tint = .secondaryLabelColor
        view.add(picture, words, remove)
        view.size(nil, 48)
        picture.size(26, 26)
        activate(picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12), picture.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 words.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10), words.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -10),
                 remove.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8), remove.centerYAnchor.constraint(equalTo: view.centerYAnchor))
        return view
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        take(files.map(\.path))
        return !files.isEmpty
    }
}

final class PluginsView: ToolList {
    init() {
        let add = ActionButton(title: "Add Plugin…", image: nil) { Plugins.choose() }
        let open = ActionButton(title: "Open Plugins Folder", image: nil) { Plugins.openFolder() }
        [add, open].forEach { $0.bezelStyle = .push }
        super.init(.pluginsChanged, buttons: [add, open], hint: "Lua scripts and .dylib plugins for mpv. They can do anything that Rise Player can, so only add those that you trust.")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var nothing: String { "No plugins" }
    override func take(_ files: [String]) { Plugins.add(files) }

    override var rows: [Row] {
        Plugins.all.map { file in
            let isScript = file.lowercased().hasSuffix(".lua")
            return Row(picture: symbol(isScript ? "scroll" : "puzzlepiece.extension", 16), title: (file as NSString).lastPathComponent, detail: isScript ? "Lua script" : "Plugin") { Plugins.remove(file) }
        }
    }
}
