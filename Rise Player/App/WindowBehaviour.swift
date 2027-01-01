import AppKit
import Combine

/// What the listener chose about the main window: how large it opens, what is behind it, and
/// what happens while it is in the Dock.
@MainActor
final class WindowBehaviour {
    static let usualSize = NSSize(width: 1180, height: 760)

    private let window: NSWindow
    private let backdrop = Backdrop()
    private var follow: Set<AnyCancellable> = []
    private var pausedByMinimising = false

    init(_ window: NSWindow) {
        self.window = window
        if let page = window.contentViewController?.view {
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(backdrop, positioned: .below, relativeTo: nil)
            backdrop.fill(page)
        }
        dress()
        let centre = NotificationCenter.default
        centre.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            switch note.object as? String {
            case "App.Theme": Theme.apply()
            case "Window.OnTop", "Window.SongInTitle": self?.dress()
            case "Hub.Material", "Hub.Acrylic.Opacity": self?.backdrop.dress()
            default: break
            }
        }.store(in: &follow)
        Player.shared.$now.receive(on: RunLoop.main).sink { [weak self] _ in self?.dress() }.store(in: &follow)
        // Whoever plays it from the Dock or the keyboard has taken over.
        Player.shared.$isPlaying.sink { [weak self] isIt in if isIt { self?.pausedByMinimising = false } }.store(in: &follow)
        centre.publisher(for: .pageTitled).sink { [weak self] _ in self?.dress() }.store(in: &follow)
        centre.publisher(for: NSWindow.didMiniaturizeNotification, object: window).sink { [weak self] _ in self?.minimised(true) }.store(in: &follow)
        centre.publisher(for: NSWindow.didDeminiaturizeNotification, object: window).sink { [weak self] _ in self?.minimised(false) }.store(in: &follow)
    }

    /// Called once the window is there with the size it had last time.
    func open() {
        switch Settings.shared.string("Window.OpenAs") {
        case "Default":
            window.setContentSize(Self.usualSize)
            window.center()
        case "Maximised":
            if let screen = window.screen ?? NSScreen.main { window.setFrame(screen.visibleFrame, display: false) }
        default: break
        }
    }

    private func dress() {
        let settings = Settings.shared
        window.level = settings.bool("Window.OnTop") ? .floating : .normal
        let now = Player.shared.now
        let words = now.map { [$0.title, $0.artist].filter { !$0.isEmpty }.joined(separator: " – ") }
        // The page is what the window is about, once its own title is out of sight. The song goes below that, or has the whole title.
        let song = settings.bool("Window.SongInTitle") ? words : nil
        let (page, isShown) = (window.contentViewController as? RootViewController)?.windowTitle ?? ("Rise Player", false)
        let title = isShown ? page : song ?? page, subtitle = isShown ? song ?? "" : ""
        if window.title != title { window.title = title }
        if window.subtitle != subtitle { window.subtitle = subtitle }
        let visibility: NSWindow.TitleVisibility = isShown ? .visible : .hidden
        if window.titleVisibility != visibility { window.titleVisibility = visibility }
    }

    // MARK: In the Dock

    func minimised(_ isIt: Bool) {
        let player = Player.shared
        guard isIt else {
            if pausedByMinimising, !player.isPlaying { player.togglePause() }
            pausedByMinimising = false
            return
        }
        guard player.isPlaying, !pausedByMinimising, !PopOut.shared.isShown else { return }
        let args: JSON = ["when": Settings.shared.string("Player.PauseMinimised"), "isVideo": player.now?.isVideo == true]
        guard (try? Core.call("window.pausesMinimised", args)).flatMap(Core.object) as? Bool == true else { return }
        player.togglePause()
        pausedByMinimising = true
    }
}

/// What is behind the pages: the window's own colour, or the desktop through it. macOS makes it solid by itself
/// for whoever asked for less transparency.
final class Backdrop: NSView {
    private let desktop = NSVisualEffectView()
    private let cover = FillView(.windowBackgroundColor)

    init() {
        super.init(frame: .zero)
        desktop.blendingMode = .behindWindow
        desktop.state = .followsWindowActiveState
        add(desktop, cover)
        desktop.fill(self)
        cover.fill(self)
        dress()
    }

    required init?(coder: NSCoder) { fatalError() }

    func dress() {
        let material = Settings.shared.string("Hub.Material")
        isHidden = material == "Mica"
        desktop.material = material == "Acrylic" ? .hudWindow : .underWindowBackground
        let share = material == "Acrylic" ? Double(Settings.shared.int("Hub.Acrylic.Opacity")) / 100 : 0.4
        // A dynamic colour loses its light and dark once it has an alpha, unless it is asked anew.
        cover.colour = NSColor(name: nil) { look in
            var made = NSColor.windowBackgroundColor
            look.performAsCurrentDrawingAppearance { made = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? made }
            return made.withAlphaComponent(share)
        }
    }
}

extension Notification.Name {
    /// The window may be about something else now.
    static let pageTitled = Notification.Name("pageTitled")
}
