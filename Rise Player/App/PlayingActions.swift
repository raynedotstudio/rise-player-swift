import AppKit
import UniformTypeIdentifiers

/// What can be done with what plays.
extension Actions {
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
