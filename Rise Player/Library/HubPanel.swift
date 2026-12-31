import AppKit
import Combine

/// What has a side to pin the queue and the lyrics to.
protocol PanelHost: NSViewController {}

/// The queue or the lyrics over the end of the open page. Pinned they have a place of their own, and otherwise a click elsewhere puts them away.
final class HubPanel: NSViewController, PanelHost {
    private(set) var panel: NowPlayingViewController.Panel?
    var changed: () -> Void = {}

    private let glass = GlassView()
    /// Covers go by under it, so the words need more than glass behind them.
    private let shade = FillView(corners: 18)
    private var inside: NSViewController?
    private var holder: NSView?
    private weak var content: ContentViewController?
    private weak var bar: MediaBar?
    private var width: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!
    private var monitor: Any?
    private var follow: Set<AnyCancellable> = []
    private static let gap: CGFloat = 10
    private var isPinned: Bool { Settings.shared.bool("Player.SidebarPinned") }

    override func loadView() {
        view = PanelView { [weak self] in self?.show(nil) } dressed: { [weak self] in self?.tint() }
        view.isHidden = true
        glass.cornerRadius = 18
        view.add(glass)
        glass.fill(view)
        width = view.widthAnchor.constraint(equalToConstant: 340)
        width.isActive = true
        Player.shared.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.tint() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, let key = note.object as? String else { return }
            if key.hasPrefix("Look.") { tint() }
            if key.hasPrefix("Player.Sidebar") { arrange(); listen() }
        }.store(in: &follow)
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func attach(to content: ContentViewController, under bar: MediaBar) {
        self.content = content
        self.bar = bar
        content.addChild(self)
        view.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(view, positioned: .below, relativeTo: bar)
        bottom = view.bottomAnchor.constraint(equalTo: content.view.bottomAnchor, constant: -Self.gap)
        activate(view.topAnchor.constraint(equalTo: content.view.safeAreaLayoutGuide.topAnchor, constant: 4), view.trailingAnchor.constraint(equalTo: content.view.trailingAnchor, constant: -Self.gap), bottom)
        content.view.postsFrameChangedNotifications = true
        bar.postsFrameChangedNotifications = true
        for part in [content.view, bar] as [NSView] {
            NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: part).sink { [weak self] _ in self?.arrange() }.store(in: &follow)
        }
    }

    // MARK: Showing it

    func show(_ new: NowPlayingViewController.Panel?) {
        guard new != panel, new != .lyrics || Player.shared.now?.isVideo != true else { return }
        let wasShown = panel != nil
        panel = new
        inside?.view.removeFromSuperview()
        inside?.removeFromParent()
        inside = nil
        holder?.removeFromSuperview()
        if let new {
            let shut = { [weak self] in self?.show(nil) ?? () }
            let made: NSViewController = new == .queue ? QueuePanel(close: shut) : LyricsPanel(close: shut)
            inside = made
            addChild(made)
            let holder = NSView(), edge = SideEdge { [weak self] at in self?.drag(to: at) }
            holder.add(shade, made.view, edge)
            shade.fill(holder)
            self.holder = holder
            glass.show(holder)
            activate(made.view.topAnchor.constraint(equalTo: holder.topAnchor, constant: 12), made.view.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -4),
                     made.view.leadingAnchor.constraint(equalTo: holder.leadingAnchor), made.view.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                     edge.leadingAnchor.constraint(equalTo: holder.leadingAnchor), edge.topAnchor.constraint(equalTo: holder.topAnchor), edge.bottomAnchor.constraint(equalTo: holder.bottomAnchor), edge.widthAnchor.constraint(equalToConstant: 7))
        }
        if new != nil, !wasShown {
            view.isHidden = false
            view.alphaValue = 0
            Motion.run(0.2, { view.animator().alphaValue = 1 })
        } else if new == nil {
            Motion.run(0.16, { view.animator().alphaValue = 0 }, then: { if self.panel == nil { self.view.isHidden = true } })
        }
        tint()
        arrange()
        listen()
        changed()
    }

    private var wanted: CGFloat {
        let chosen = CGFloat(Settings.shared.int("Player.SidebarWidth")), room = content?.view.safeAreaRect.width ?? 0
        return min(max(chosen > 1 ? chosen : 360, 300), 560, max(room - 2 * Self.gap, 300))
    }

    /// Beside the page only where that leaves enough of it, and above the bar where the two would meet.
    private func arrange() {
        guard let content, let bar, bottom != nil else { return }
        if width.constant != wanted { width.constant = wanted }
        let takes = panel != nil && isPinned && content.view.safeAreaRect.width - wanted - Self.gap >= 440
        content.sideInset = takes ? wanted + Self.gap : 0
        let meets = content.barShown && !takes && bar.frame.maxX + Self.gap > content.view.bounds.width - Self.gap - wanted
        let end = meets ? -(MediaBar.height + 16 + Self.gap) : -Self.gap
        if bottom.constant != end { bottom.constant = end }
    }

    private func drag(to x: CGFloat) {
        guard let content else { return }
        let width = content.view.bounds.width - Self.gap - content.view.convert(NSPoint(x: x, y: 0), from: nil).x
        Settings.shared.set("Player.SidebarWidth", Double(min(max(width, 300), 560).rounded()))
    }

    private func tint() {
        let page = Theme.page(Player.shared.accent, dark: Theme.isDark(view), setting: "Look.SidebarTint") ?? .windowBackgroundColor
        shade.colour = page.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.86)
    }

    // MARK: Putting it away

    private var goesByItself: Bool { panel != nil && !isPinned && Settings.shared.bool("Player.SidebarLightDismiss") }

    private func listen() {
        if goesByItself, monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated { if event.window === self?.view.window { self?.clicked(at: event.locationInWindow) } }
                return event
            }
        } else if !goesByItself, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// The bar has the buttons that open it, so a click there is none elsewhere.
    func clicked(at point: NSPoint) {
        guard goesByItself, let bar, ![view, bar].contains(where: { $0.bounds.contains($0.convert(point, from: nil)) }) else { return }
        show(nil)
    }
}

/// Keeps clicks from the page under it, and closes with Escape.
private final class PanelView: NSView {
    private let cancel: () -> Void
    private let dressed: () -> Void

    init(cancel: @escaping () -> Void, dressed: @escaping () -> Void) {
        self.cancel = cancel
        self.dressed = dressed
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { cancel() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dressed() }
}
