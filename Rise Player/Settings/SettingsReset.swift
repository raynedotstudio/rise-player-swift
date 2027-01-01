import AppKit

/// Puts settings back to their defaults, once the listener has said so.
@MainActor
enum SettingsReset {
    static func footer(_ pane: SettingsPane) -> NSView? {
        guard !keys(pane).isEmpty else { return nil }
        let button = ActionButton(title: "Reset \(pane.title) Settings…", image: nil) { askPane(pane) }
        button.bezelStyle = .push
        let row = stack(.horizontal, 0, [NSView(), button])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 0, right: 0)
        return row
    }

    /// Those with a row in the pane, and what its sheets change.
    static func keys(_ pane: SettingsPane) -> [String] {
        let own = pane.groups().flatMap(\.rows).flatMap(\.keys) + pane.pages.flatMap(keys)
        return switch pane {
        case .playback: own + ["Player.Shortcuts", "Player.ShortcutPreset"]
        case .personalise: own + ["Player.TransportLayout", "Player.TransportPreset"]
        default: own
        }
    }

    static func reset(_ keys: [String]) {
        for key in Set(keys) where !SettingsStore.isLyrics(key) { Settings.shared.remove(key) }
        if keys.contains(where: SettingsStore.isLyrics) { Extensions.shared.ask("lyrics.settings.reset") }
    }

    static func reset(_ pane: SettingsPane) {
        reset(keys(pane))
        // The equaliser keeps its own.
        if pane == .playback { Commands.run("sound.reset") }
    }

    static func resetAll() {
        let area = (try? Core.call("settings.area", ["group": NSNull(), "page": NSNull()])).flatMap(Core.object) as? JSON
        reset((area?["keys"] as? [String] ?? []) + SettingsPane.allCases.flatMap(keys))
        Extensions.shared.ask("lyrics.settings.reset")
        Commands.run("sound.reset")
    }

    static func askPane(_ pane: SettingsPane) {
        ask("Reset \(pane.title) settings?", "These, and the pages and sheets they open, go back to their defaults. You can’t undo this.\n\nYour library folders, accounts, history and extensions are kept.") { reset(pane) }
    }

    static func ask(_ group: SettingsGroup) {
        let names = group.rows.filter { $0.keys.contains(where: SettingsStore.isChanged) && !$0.title.isEmpty }.map(\.title)
        ask("Reset \(group.title)?", "Goes back to the default: \(names.joined(separator: ", ")). You can’t undo this.") { SettingsStore.reset(group.rows.flatMap(\.keys)) }
    }

    static func askAll() {
        ask("Reset all settings?", "All of your settings go back to their defaults, including shortcuts and controls. You can’t undo this.\n\nYour library folders, playlists, accounts, history and extensions are kept.", resetAll)
    }

    static func ask(_ title: String, _ message: String, button: String = "Reset", over: NSWindow? = nil, _ done: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addDestructiveButton(button)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard let window = over ?? SettingsWindow.host else { return }
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { done() } }
    }
}
