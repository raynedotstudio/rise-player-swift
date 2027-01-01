import AppKit

/// What this is, who made it and what it is made of.
@MainActor
enum AboutSettings {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private static let windows = "https://github.com/raynedotstudio/rise-player-windows"
    static let feedback = windows + "/issues/new/choose"
    static let privacy = windows + "/blob/main/docs/PRIVACY.md"

    static var details: String {
        #if arch(arm64)
        let machine = "Apple silicon"
        #else
        let machine = "Intel"
        #endif
        return "Rise Player \(shownVersion(version)) (\(version)), \(machine), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    private static let projects = [
        ("mpv", "Plays the sound and pictures. GPL-2.0+", "https://mpv.io"), ("FFmpeg", "Reads and converts media", "https://ffmpeg.org"),
        ("yt-dlp", "Finds online videos. Unlicense", "https://github.com/yt-dlp/yt-dlp"), ("LRCLIB", "Lyrics", "https://lrclib.net"),
        ("Unison", "Lyrics", "https://docs.betterlyrics.org/unison"), ("MusicBrainz", "Knows discs and albums", "https://musicbrainz.org"),
        ("Cover Art Archive", "Album covers", "https://coverartarchive.org"), ("libimobiledevice", "Talks to iPhone and iPod. LGPL-2.1", "https://libimobiledevice.org"),
    ]

    static var groups: [SettingsGroup] {
        [SettingsGroup("", [.wide("") {
            let picture = NSImageView(image: NSApp.applicationIconImage)
            picture.size(64, 64)
            weak var button: IconButton?
            let copy = IconButton("doc.on.doc", "Copy version details", side: 24, points: 11) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(details, forType: .string)
                button?.set("checkmark", "Copied")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { button?.set("doc.on.doc", "Copy version details") }
            }
            button = copy
            let words = stack(.vertical, 2, [label("Rise Player", 20, .semibold), stack(.horizontal, 4, [label("Version \(shownVersion(version))", 12, .regular, .secondaryLabelColor), copy])])
            let row = stack(.horizontal, 14, [picture, words, NSView()])
            return (row, {})
        }]), SettingsGroup("Links", [
            link("What’s new", "The changes in each version", Updates.releases),
            link("Send feedback", "Report a problem or suggest something", feedback),
            link("Source code", "Browse the code on GitHub", "https://github.com/raynedotstudio/rise-player-swift"),
            link("Contribute", "Help to make Rise Player better", windows + "/blob/main/docs/CONTRIBUTING.md"),
            link("rayne.studio", "More from the makers of Rise Player", "https://github.com/raynedotstudio"),
            link("Privacy policy", "What Rise Player stores, and what it sends", privacy),
            link("Licence", "GNU General Public Licence, version 3", windows + "/blob/main/docs/LICENSE"),
        ]), SettingsGroup("Open source projects", projects.map(link) + [
            .button("Licences", "Of everything that is inside the app", "Show…") { _ in Licences.show() }.shown { !Licences.all.isEmpty },
        ])]
    }

    private static func link(_ title: String, _ details: String, _ address: String) -> SettingsRow {
        SettingsRow(title: title, details: details) {
            let made = IconButton("arrow.up.forward", "Open \(title)", side: 26, points: 12) { Links.open(address) }
            made.hint = "Open in your browser"
            made.refusesFirstResponder = false
            return (made, {})
        }
    }
}

/// The licences that come with the app, one at a time.
final class Licences: NSViewController {
    private static let folder = Bundle.main.resourceURL?.appendingPathComponent("Licences")

    static let all: [(name: String, files: [URL])] = {
        let files = FileManager.default
        guard let folder, let names = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else { return [] }
        return names.filter(\.hasDirectoryPath).sorted { $0.lastPathComponent < $1.lastPathComponent }.map { one in
            (one.lastPathComponent, ((try? files.contentsOfDirectory(at: one, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path })
        }
    }()

    static func show() {
        guard let window = SettingsWindow.host, window.attachedSheet == nil else { return }
        window.contentViewController?.presentAsSheet(Licences())
    }

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }

    override func loadView() {
        view = NSView()
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.textContainerInset = NSSize(width: 8, height: 8)
        scroll.borderType = .lineBorder
        scroll.size(600, 380)
        let choice = NSPopUpButton()
        choice.addItems(withTitles: Self.all.map(\.name))
        choice.setAccessibilityLabel("Project")
        let show = { [unowned choice] in
            guard Self.all.indices.contains(choice.indexOfSelectedItem) else { return }
            text.string = Self.all[choice.indexOfSelectedItem].files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n\n")
            text.scroll(.zero)
        }
        choice.act(show)
        show()
        let done = LibrarySettings.push("Done") { [weak self] _ in self?.dismiss(nil) }
        done.keyEquivalent = "\r"
        let row = stack(.horizontal, 8, [NSView(), done])
        let column = stack(.vertical, 12, [choice, scroll, row])
        row.widthAnchor.constraint(equalTo: scroll.widthAnchor).isActive = true
        view.add(column)
        column.fill(view, 20)
    }
}
