import AppKit
import UniformTypeIdentifiers

/// Which app opens music and videos. macOS keeps that for each kind of file, and may ask the listener itself.
@MainActor
enum DefaultPlayer {
    enum Kind { case music, videos }

    private static func types(_ kind: Kind) -> [UTType] {
        let all = kind == .music ? Core.formats.audio : Core.formats.video
        var seen: Set<UTType> = []
        return all.sorted().compactMap { UTType(filenameExtension: String($0.dropFirst())) }.filter { type in
            !type.isDynamic && (type.conforms(to: .audio) || type.conforms(to: .movie)) && seen.insert(type).inserted
        }
    }

    /// The app that opens the most usual file of the kind.
    static func app(_ kind: Kind) -> URL? { NSWorkspace.shared.urlForApplication(toOpen: kind == .music ? .mp3 : .mpeg4Movie) }
    static func isRise(_ kind: Kind) -> Bool { app(kind).flatMap(Bundle.init(url:))?.bundleIdentifier == Bundle.main.bundleIdentifier }
    static func name(_ kind: Kind) -> String { app(kind).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "No app" }

    /// Only ever from the listener's own click.
    static func choose(_ kind: Kind, then: @escaping @MainActor () -> Void) {
        Task {
            var refused: Error?
            for type in types(kind) {
                do { try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) } catch { refused = error }
            }
            if let refused, !isRise(kind) { Notices.error("Couldn’t change the default player", refused.localizedDescription) }
            then()
        }
    }

    static var rows: [SettingsRow] { [row(.music, "Music opens with"), row(.videos, "Videos open with")] }

    static func row(_ kind: Kind, _ title: String) -> SettingsRow {
        SettingsRow(title: title, words: "default player open") {
            let words = label("", 12, .regular, .secondaryLabelColor)
            weak var button: NSButton?
            @MainActor func show() {
                words.stringValue = name(kind)
                button?.isHidden = isRise(kind)
            }
            let use = LibrarySettings.push("Use Rise Player") { _ in choose(kind, then: show) }
            button = use
            return (stack(.horizontal, 8, [words, use]), show)
        }
    }
}

@MainActor
enum Restart {
    /// Opens the app again, and then ends this one.
    static func now() {
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: how) { app, _ in
            DispatchQueue.main.async { if app != nil { NSApp.terminate(nil) } }
        }
    }
}
