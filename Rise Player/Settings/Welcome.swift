import AppKit

/// What a new listener is asked first. Everything here is in Settings too, and all of it can be skipped.
@MainActor
enum Welcome {
    private static var window: NSWindow?

    static func showIfNew() { if !Settings.shared.bool("Player.HasSeenWelcome") { show() } }

    static func show() {
        let window = window ?? make()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func make() -> NSWindow {
        let made = NSWindow(contentViewController: WelcomeSteps())
        made.styleMask = [.titled, .closable, .fullSizeContentView]
        made.title = "Welcome to Rise Player"
        made.titleVisibility = .hidden
        made.titlebarAppearsTransparent = true
        made.isMovableByWindowBackground = true
        made.isReleasedWhenClosed = false
        made.setContentSize(NSSize(width: 600, height: 560))
        made.center()
        window = made
        return made
    }

    static func finish() {
        Settings.shared.set("Player.HasSeenWelcome", true)
        window?.close()
        window = nil
    }
}

final class WelcomeSteps: NSViewController {
    struct Step { let title: String; let details: String; let groups: () -> [SettingsGroup] }

    static var steps: [Step] {
        let find = { (pane: SettingsPane, keys: [String]) -> [SettingsRow] in
            let rows = pane.groups().flatMap(\.rows)
            return keys.compactMap { key in rows.first { $0.keys == [key] } }
        }
        var steps = [
            Step(title: "Choose Your Music and Video Folders", details: "Songs and videos stay where they are.") {
                [SettingsGroup("", Array(LibrarySettings.groups[0].rows.prefix(1)))]
            },
            Step(title: "Personalise", details: "") {
                [SettingsGroup("", [themes] + find(.personalise, ["Player.AccentColour", "Hub.Material"]))]
            },
            Step(title: "Playback", details: "") {
                [SettingsGroup("", find(.playback, ["Player.Crossfade.Enabled", "Player.SmartVolume"]))]
            },
            Step(title: Extensions.shared.has(.lyrics) ? "Lyrics and Artist Info" : "Artist Info", details: "") {
                [SettingsGroup("", [.toggle("lyrics:internetFallback", "Find lyrics online", "For songs that don’t have any. The song’s title, artist and album are sent to online services").shown { Extensions.shared.has(.lyrics) },
                                    .toggle("Internet.ArtistArt", "Get artist pictures and info from the internet", "Artist and album names are sent to online services")])]
            },
            Step(title: "Default Media Player", details: "macOS may ask you to confirm.") { [SettingsGroup("", DefaultPlayer.rows)] },
        ]
        if Commands.all["streaming.accounts"] != nil {
            steps.insert(Step(title: "Sign In to a Streaming Service", details: "Optional. You can also do this later in Settings.") {
                [SettingsGroup("", [.command("streaming.accounts", "Accounts", "Apple Music and Spotify", "Sign In…")])]
            }, at: 1)
        }
        return steps
    }

    private let steps = WelcomeSteps.steps
    private(set) var step = -1
    private let holder = NSView()
    private let heading = label("", 24, .bold)
    private let details = label("", 13, .regular, .secondaryLabelColor)
    private let dots = stack(.horizontal, 8, [])
    private var back: NSButton!
    private var next: NSButton!
    private var skip: NSButton!

    override func loadView() {
        let glass = NSVisualEffectView()
        glass.material = .windowBackground
        view = glass
        view.size(600, 560)
        back = LibrarySettings.push("Back") { [weak self] _ in self.map { $0.go($0.step - 1) } }
        skip = LibrarySettings.push("Skip Setup") { _ in Welcome.finish() }
        next = LibrarySettings.push("Get Started") { [weak self] _ in
            guard let self else { return }
            if step == steps.count - 1 { Welcome.finish() } else { go(step + 1) }
        }
        next.keyEquivalent = "\r"
        for button in [back!, skip!, next!] { button.controlSize = .large }
        for _ in steps {
            let dot = FillView(.tertiaryLabelColor, corners: 3.5)
            dot.size(7, 7)
            dots.addArrangedSubview(dot)
        }
        dots.setAccessibilityElement(true)
        dots.setAccessibilityRole(.group)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        view.add(heading, details, holder, back, skip, next, dots)
        activate(heading.centerXAnchor.constraint(equalTo: view.centerXAnchor), heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 48),
                 heading.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -60),
                 details.centerXAnchor.constraint(equalTo: view.centerXAnchor), details.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 6),
                 holder.topAnchor.constraint(equalTo: details.bottomAnchor, constant: 14), holder.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 30),
                 holder.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -30), holder.bottomAnchor.constraint(equalTo: next.topAnchor, constant: -16),
                 next.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24), next.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
                 next.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
                 back.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24), back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
                 skip.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24), skip.centerYAnchor.constraint(equalTo: next.centerYAnchor),
                 dots.centerXAnchor.constraint(equalTo: view.centerXAnchor), dots.centerYAnchor.constraint(equalTo: next.centerYAnchor))
        go(-1)
    }

    func go(_ new: Int) {
        guard new >= -1, new < steps.count else { return }
        step = new
        for old in children {
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        holder.subviews.forEach { $0.removeFromSuperview() }
        let isFirst = new < 0
        heading.isHidden = isFirst
        details.isHidden = isFirst
        back.isHidden = isFirst
        dots.isHidden = isFirst
        skip.isHidden = !isFirst
        next.title = isFirst ? "Get Started" : new == steps.count - 1 ? "Done" : "Next"
        if isFirst {
            let picture = NSImageView(image: NSApp.applicationIconImage)
            picture.size(128, 128)
            let words = label("Your music and videos, all in one place.", 14, .regular, .secondaryLabelColor)
            let column = stack(.vertical, 10, [picture, label("Welcome to Rise Player", 28, .bold), words])
            column.alignment = .centerX
            holder.add(column)
            activate(column.centerXAnchor.constraint(equalTo: holder.centerXAnchor), column.centerYAnchor.constraint(equalTo: holder.centerYAnchor))
            return
        }
        heading.stringValue = steps[new].title
        details.stringValue = steps[new].details
        for (index, dot) in dots.arrangedSubviews.enumerated() { (dot as? FillView)?.colour = index == new ? .controlAccentColor : .tertiaryLabelColor }
        dots.setAccessibilityLabel("Step \(new + 1) of \(steps.count)")
        let form = SettingsForm(steps[new].groups())
        addChild(form)
        holder.add(form.view)
        form.view.fill(holder)
        view.window?.recalculateKeyViewLoop()
    }

    /// Closing the window is skipping.
    override func viewDidDisappear() {
        super.viewDidDisappear()
        if !Settings.shared.bool("Player.HasSeenWelcome") { Settings.shared.set("Player.HasSeenWelcome", true) }
    }

    /// Three small windows to choose from.
    private static var themes: SettingsRow {
        .wide("App theme", keys: ["App.Theme"]) {
            var cards: [ThemeCard] = []
            cards = [("Default", "System"), ("Light", "Light"), ("Dark", "Dark")].map { value, name in ThemeCard(value, name) }
            let row = stack(.horizontal, 14, cards)
            let holder = NSView()
            holder.add(row)
            activate(row.centerXAnchor.constraint(equalTo: holder.centerXAnchor), row.topAnchor.constraint(equalTo: holder.topAnchor), row.bottomAnchor.constraint(equalTo: holder.bottomAnchor))
            return (holder, { cards.forEach { $0.sync() } })
        }
    }
}

private final class ThemeCard: NSButton {
    private let value: String
    private let name: String

    init(_ value: String, _ name: String) {
        self.value = value
        self.name = name
        super.init(frame: .zero)
        setButtonType(.radio)
        isBordered = false
        title = name
        size(130, 104)
        act { Settings.shared.set("App.Theme", value) }
    }

    required init?(coder: NSCoder) { fatalError() }
    func sync() { state = Settings.shared.string("App.Theme") == value ? .on : .off; needsDisplay = true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }

    override func draw(_ dirtyRect: NSRect) {
        let picture = NSRect(x: 5, y: isFlipped ? 5 : 27, width: bounds.width - 10, height: 72)
        let shape = NSBezierPath(roundedRect: picture, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        func paint(_ dark: Bool, _ part: NSRect) {
            NSColor(white: dark ? 0.13 : 0.96, alpha: 1).setFill()
            part.fill()
            NSColor(white: dark ? 0.24 : 0.85, alpha: 1).setFill()
            NSRect(x: part.minX, y: part.minY, width: part.width * 0.28, height: part.height).fill()
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: part.minX + part.width * 0.38, y: part.midY - 5, width: part.width * 0.4, height: 10), xRadius: 5, yRadius: 5).fill()
        }
        if value == "Default" {
            let (left, right) = picture.divided(atDistance: picture.width / 2, from: .minXEdge)
            paint(false, left)
            paint(true, right)
        } else {
            paint(value == "Dark", picture)
        }
        NSGraphicsContext.restoreGraphicsState()
        let isOn = state == .on
        (isOn ? NSColor.controlAccentColor : .separatorColor).setStroke()
        shape.lineWidth = isOn ? 3 : 1
        shape.stroke()
        let words = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: isOn ? .semibold : .regular), .foregroundColor: NSColor.labelColor])
        words.draw(at: NSPoint(x: bounds.midX - words.size().width / 2, y: isFlipped ? 82 : 5))
    }
}
