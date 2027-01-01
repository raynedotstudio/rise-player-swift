import AppKit

/// Folders, what is hidden, what is kept of what was played, and the pictures saved on this Mac.
@MainActor
enum LibrarySettings {
    static var groups: [SettingsGroup] {
        [SettingsGroup("Music and videos", [.wide("Library locations", words: "folders music videos") {
            let made = EditableList("Library locations", empty: "No folders added", removeName: "Remove folder", extra: [push("Rescan") { _ in Library.shared.scan() }],
                                    add: { _ in Actions.addFolder() }, removed: { $0.forEach(Library.shared.remove) })
            let summary = label("", 11, .regular, .secondaryLabelColor)
            let column = stack(.vertical, 8, [summary, made])
            made.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            return (column, {
                summary.stringValue = said
                made.items = Library.shared.folders.map { .init(id: $0, title: ($0 as NSString).abbreviatingWithTildeInPath, symbol: "folder") }
            })
        }, .page(.onlineInfo, "Artist pictures, animated covers, biographies and album notes"), .page(.storage, "Saved artwork and hidden items")]), SettingsGroup("CDs and files", [
            .choice("Cd.Rip.Format", "Format for copying CDs", [("AAC", "AAC (default)"), ("MP3", "MP3"), ("WMA", "WMA"), ("FLAC", "FLAC (lossless)"), ("ALAC", "ALAC (lossless)")]),
            .number("Cd.Rip.Bitrate", "Quality of copied CDs", [96, 128, 192, 256, 320]) { $0 == 256 ? "256 kbps (default)" : "\($0) kbps" }
                .when { !["FLAC", "ALAC"].contains(Settings.shared.string("Cd.Rip.Format")) },
            .button("Right-click menu in Finder", "Get Info and Convert are under Services for music and video files. macOS turns them on and off, in Keyboard Shortcuts", "Keyboard Settings…") { _ in
                Links.open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
            }.shown { Extensions.shared.has(.tags) },
        ])]
    }

    /// The pictures that are kept, and what the library leaves out.
    static var storage: [SettingsGroup] {
        [SettingsGroup("Saved artwork", [
            .toggle("Library.Cache.AlbumArt", "Keep album covers on this Mac", "Loads them faster"),
            saved("Delete saved album covers", "albums"),
            .toggle("Library.Cache.ArtistArt", "Keep artist pictures on this Mac", "Loads them faster and uses less data"),
            saved("Delete saved artist pictures", "artists"),
            .toggle("Library.Cache.VideoThumbnails", "Keep video thumbnails on this Mac", "Loads them faster"),
            saved("Delete saved video thumbnails", "videos"),
        ]), SettingsGroup("Hidden items", [.wide("", "Songs, albums and videos you’ve hidden from the library") {
            let show = push("Show All") { _ in Library.shared.unhide(Settings.shared.strings("Library.HiddenPaths")) }
            let made = EditableList("Hidden items", empty: "Nothing is hidden", height: 90, removeName: "Show in the library again", extra: [show],
                                    removed: { Library.shared.unhide($0) })
            return (made, {
                let hidden = Settings.shared.strings("Library.HiddenPaths")
                show.isEnabled = !hidden.isEmpty
                made.items = hidden.map { path in
                    let name = path as NSString
                    return .init(id: path, title: path.contains("://") ? path : (name.lastPathComponent as NSString).deletingPathExtension,
                                 details: path.contains("://") ? "" : (name.deletingLastPathComponent as NSString).lastPathComponent, symbol: "eye.slash")
                }
            })
        }])]
    }

    static var history: SettingsGroup {
        SettingsGroup("History", [
            .toggle("Privacy.ShowRecentMedia", "Recently played", "Shown on the home page"),
            .number("Privacy.RecentCount", "How many to show", [6, 12, 24, 48]) { "\($0)" }.when("Privacy.ShowRecentMedia"),
            .button("Clear recently played", "Clear…") { _ in
                SettingsReset.ask("Clear recently played?", "The songs and videos themselves stay where they are. You can’t undo this.", button: "Clear") { Settings.shared.forgetRecent(nil) }
            }.when { !Settings.shared.recent().isEmpty },
            .toggle("Privacy.PlaybackPositionHistory", "Remember where I stopped", "Offers to pick up from there next time. Only saved on this Mac"),
            .toggle("Player.Resume.Auto", "Resume without asking").when("Privacy.PlaybackPositionHistory"),
            .button("Clear saved positions", "Clear…") { _ in
                SettingsReset.ask("Clear saved positions?", "Everything starts from the beginning next time. You can’t undo this.", button: "Clear") { Settings.shared.forgetPositions() }
            },
        ])
    }

    static var heldBack: SettingsRow {
        .button("Songs you asked to hear less", "Clear…", said: heldBackWords) { _ in
                SettingsReset.ask("Clear the songs you asked to hear less?", "They are suggested as often as any other song again. You can’t undo this.", button: "Clear") {
                    _ = Settings.shared.call("suggestions.clear")
                    Settings.shared.told("Suggestions")
                }
            }.when { heldBackCount.reduce(0, +) > 0 }
    }

    /// What the folders hold so far.
    private static var said: String {
        guard !Library.shared.folders.isEmpty else { return "Add the folders that your music and videos are in." }
        guard let library = Library.shared.current() else { return "Looking for music and videos…" }
        return "\(Format.count(library.entries(.songs).count, "song")), \(Format.count(library.entries(.videos).count, "video"))"
    }

    static func push(_ title: String, _ act: @escaping (NSButton) -> Void) -> NSButton {
        weak var itself: ActionButton?
        let made = ActionButton(title: title, image: nil) { if let itself { act(itself) } }
        itself = made
        made.bezelStyle = .push
        return made
    }

    // MARK: Songs held back

    private static var heldBackCount: [Int] {
        switch Settings.shared.call("suggestions.count") {
        case let list as [NSNumber]: list.map(\.intValue)
        case let named as [String: NSNumber]: [named["less"]?.intValue ?? 0, named["never"]?.intValue ?? 0]
        default: [0, 0]
        }
    }

    private static func heldBackWords() -> String {
        let count = heldBackCount
        return count.reduce(0, +) == 0 ? "None" : "\(count[0]) less often, \(count.count > 1 ? count[1] : 0) never"
    }

    // MARK: Pictures

    private static func folder(_ kind: String) -> URL? {
        let folders = (try? Core.call("pictures.folders")).flatMap(Core.object) as? [String: String]
        return folders?[kind].map { URL(fileURLWithPath: $0) }
    }

    nonisolated static func size(of folder: URL) -> Int {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
    }

    private static func saved(_ title: String, _ kind: String) -> SettingsRow {
        SettingsRow(title: title, words: "cache clear storage size") {
            let words = label("", 12, .regular, .secondaryLabelColor)
            weak var button: NSButton?
            @MainActor func measure() {
                guard let folder = folder(kind) else { return }
                Task {
                    let bytes = await Task.detached(priority: .utility) { size(of: folder) }.value
                    words.stringValue = bytes == 0 ? "None" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                    button?.isEnabled = bytes > 0
                }
            }
            let delete = push("Delete…") { _ in
                SettingsReset.ask("\(title)?", "They are fetched or made again when they are next needed.", button: "Delete") {
                    button?.isEnabled = false
                    Task {
                        _ = await Task.detached { try? Core.call("pictures.clear", ["kind": kind]) }.value
                        Artwork.shared.forgetAll()
                        NotificationCenter.default.post(name: .libraryChanged, object: nil)
                        measure()
                    }
                }
            }
            button = delete
            delete.setAccessibilityLabel(title)
            // The row turns its button on; the size then says whether there is anything to delete.
            return (stack(.horizontal, 8, [words, delete]), measure)
        }
    }
}
