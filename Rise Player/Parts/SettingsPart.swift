import AppKit

/// Settings, shortcuts and help. It comes first, so that the other parts can bring better commands of the same name.
@MainActor
enum SettingsPart {
    static func start() {
        Commands.add("settings", "Settings…", "gearshape") { SettingsWindow.show() }
        // The second is its name among the playback buttons.
        for id in ["customiseControls", "customise"] { Commands.add(id, "Customise Playback Buttons…", "slider.horizontal.3") { ControlsEditor.show() } }
        Commands.add("shortcuts", "Keyboard Shortcuts…", "keyboard") {
            SettingsWindow.show(.playback)
            ShortcutsEditor.show()
        }

        Menus.add(to: .help) {
            [ActionItem("Welcome to Rise Player") { Welcome.show() }, ActionItem("Keyboard Shortcuts…") { Commands.run("shortcuts") }, .separator(),
             ActionItem("Send Feedback") { Links.open(AboutSettings.feedback) }, ActionItem("Privacy Policy") { Links.open(AboutSettings.privacy) }]
        }
        Shortcuts.listen()
    }

    /// The standard panel, with who made it.
    static func about() {
        let words = NSMutableAttributedString(string: "A music and video player from rayne.studio.\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        for (title, address) in [("Privacy Policy", AboutSettings.privacy), ("Send Feedback", AboutSettings.feedback)] {
            words.append(NSAttributedString(string: "\n" + title, attributes: [.font: NSFont.systemFont(ofSize: 11), .link: address]))
        }
        let middle = NSMutableParagraphStyle()
        middle.alignment = .center
        words.addAttribute(.paragraphStyle, value: middle, range: NSRange(location: 0, length: words.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: words, .applicationVersion: shownVersion(AboutSettings.version), .version: AboutSettings.version])
    }
}
