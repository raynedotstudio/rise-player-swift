import AppKit
import Combine

/// What has a side to pin the queue and the lyrics to.
protocol PanelHost: NSViewController {}

/// What the queue and the lyrics can be beside: the pages, and Now Playing.
@MainActor
protocol PanelPlace: AnyObject {
    /// What it lies in, and what of that stays over it.
    var panelArea: NSView { get }
    var panelLid: NSView? { get }
    /// How wide the page is that it would share, and how much of that the page keeps.
    var panelRoom: CGFloat { get }
    /// The controls at the bottom, which it ends above where the two would meet.
    var panelFoot: NSView { get }
    var isPanelFootShown: Bool { get }
    /// Leaves as much of the end as a pinned one takes, or as one that lies over the page covers.
    func give(_ width: CGFloat, isColumn: Bool)
    /// What to move along rather than have it jump.
    var panelMoves: [NSView] { get }
}

/// The queue, the lyrics, the settings or the look of the video at the end of the window, the same wherever the listener is. Pinned it is a column of its own from top to
/// bottom, which the page moves aside for. Otherwise it lies over the page, and a click elsewhere puts it away.
final class HubPanel: NSViewController, PanelHost {
    typealias Panel = NowPlayingViewController.Panel
    private(set) var panel: Panel?
    var changed: () -> Void = {}

    private let glass = GlassView()
    private let holder = NSView()
    /// Covers go by under it, so the words need more than glass behind them.
    private let shade = FillView(corners: 18)
    private let line = FillView(.separatorColor)
    private var inside: NSViewController?
    private weak var place: PanelPlace?
    private var width: NSLayoutConstraint!
    private var end: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!
    private var top: NSLayoutConstraint!
    private var insideTop: NSLayoutConstraint?
    private var monitor: Any?
    private var turn = 0
    private var follow: Set<AnyCancellable> = []
    private static let gap: CGFloat = 10
    /// What the page needs for itself beside a column.
    private static let least: CGFloat = 440
    private var isPinned: Bool { Settings.shared.bool("Player.SidebarPinned") }
    /// Whether it has a place of its own now.
    private(set) var isColumn = false
    /// When the click was that put it away, which is not to do anything else.
    private(set) var clickedAway: TimeInterval = -1

    override func loadView() {
        view = PanelView { [weak self] in self?.show(nil) } dressed: { [weak self] in self?.tint() }
        view.isHidden = true
        glass.cornerRadius = 18
        view.add(glass, line)
        glass.fill(view)
        let edge = SideEdge { [weak self] at in self?.drag(to: at) }
        holder.add(shade, edge)
        shade.fill(holder)
        glass.show(holder)
        width = view.widthAnchor.constraint(equalToConstant: 340)
        activate(width, line.leadingAnchor.constraint(equalTo: view.leadingAnchor), line.widthAnchor.constraint(equalToConstant: 1), line.topAnchor.constraint(equalTo: view.topAnchor), line.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 edge.leadingAnchor.constraint(equalTo: holder.leadingAnchor), edge.topAnchor.constraint(equalTo: holder.topAnchor), edge.bottomAnchor.constraint(equalTo: holder.bottomAnchor), edge.widthAnchor.constraint(equalToConstant: 6))
        Player.shared.$now.receive(on: RunLoop.main).sink { [weak self] _ in if self?.panel?.applies == false { self?.show(nil) } }.store(in: &follow)
        Player.shared.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.tint() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, let key = note.object as? String else { return }
            if key.hasPrefix("Look.") { tint() }
            guard key.hasPrefix("Player.Sidebar") else { return }
            // While its edge is dragged everything keeps up with the pointer.
            settle(key == "Player.SidebarPinned") { self.arrange() }
            listen()
        }.store(in: &follow)
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func attach(to place: PanelPlace, of host: NSViewController) {
        self.place = place
        host.addChild(self)
        let area = place.panelArea
        view.translatesAutoresizingMaskIntoConstraints = false
        area.addSubview(view, positioned: place.panelLid == nil ? .above : .below, relativeTo: place.panelLid)
        bottom = view.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -Self.gap)
        top = view.topAnchor.constraint(equalTo: area.topAnchor)
        end = view.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -Self.gap)
        activate(top, end, bottom)
        for part in [area, place.panelFoot] {
            part.postsFrameChangedNotifications = true
            NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: part).sink { [weak self] _ in self?.arrange() }.store(in: &follow)
        }
    }

    // MARK: Showing it

    func show(_ new: Panel?, animated: Bool = true) {
        guard new != panel, new?.applies != false else { return }
        let old = panel, before = inside
        panel = new
        turn += 1
        if let new {
            let made = make(new)
            if old != nil {
                // One in place of the other: only what is in it changes.
                remove(before)
                if animated { Motion.slideIn(made.view, by: CGVector(dx: 18, dy: 0)) }
                inside?.view.layoutSubtreeIfNeeded()
            } else {
                remove(before)
                view.isHidden = false
                view.layer?.removeAnimation(forKey: "leaving")
                tint()
                settle(animated) { self.arrange() }
                if animated { Motion.slideIn(view, by: CGVector(dx: width.constant + Self.gap, dy: 0), fades: false, seconds: Motion.settles) }
            }
        } else {
            settle(animated) { self.arrange() }
            leave(animated)
        }
        listen()
        changed()
    }

    private func make(_ new: Panel) -> NSViewController {
        let shut = { [weak self] in self?.show(nil) ?? () }
        let made: NSViewController = switch new {
        case .queue: QueuePanel(close: shut)
        case .lyrics: LyricsPanel(close: shut)
        case .settings: SettingsPanel(close: shut)
        case .video: VideoPanel(close: shut)
        }
        addChild(made)
        made.view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(made.view, positioned: .above, relativeTo: shade)
        let above = made.view.topAnchor.constraint(equalTo: holder.topAnchor, constant: insideTop?.constant ?? 12)
        insideTop = above
        activate(above, made.view.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -4),
                 made.view.leadingAnchor.constraint(equalTo: holder.leadingAnchor), made.view.trailingAnchor.constraint(equalTo: holder.trailingAnchor))
        inside = made
        return made
    }

    private func remove(_ old: NSViewController?) {
        old?.view.removeFromSuperview()
        old?.removeFromParent()
    }

    /// Slides out as it came. The page has its room back by then.
    private func leave(_ animated: Bool) {
        let turn = turn
        let done = { [weak self] in
            guard let self, self.turn == turn, panel == nil else { return }
            remove(inside)
            inside = nil
            view.isHidden = true
            view.layer?.removeAnimation(forKey: "leaving")
        }
        guard animated, Motion.isOn, view.window != nil, let layer = view.layer else { return done() }
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.toValue = width.constant + Self.gap
        move.isAdditive = true
        move.duration = 0.22
        move.timingFunction = CAMediaTimingFunction(name: .easeIn)
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { done() } }
        layer.add(move, forKey: "leaving")
        CATransaction.commit()
    }

    // MARK: Where it is

    private var wanted: CGFloat {
        let chosen = CGFloat(Settings.shared.int("Player.SidebarWidth")), room = place?.panelRoom ?? 0
        return min(max(chosen > 1 ? chosen : 360, 300), 560, max(room - 2 * Self.gap, 300))
    }

    /// Has the page change at once and lets what is on it follow.
    private func settle(_ animated: Bool = true, _ change: () -> Void) {
        guard animated, let place, place.panelArea.window != nil else { return change() }
        Motion.settle({ place.panelMoves }) {
            change()
            place.panelArea.layoutSubtreeIfNeeded()
        }
    }

    /// Beside the page only where that leaves enough of it, and above the controls where the two would meet.
    private func arrange() {
        guard let place, bottom != nil else { return }
        let area = place.panelArea, wanted = wanted
        if width.constant != wanted { width.constant = wanted }
        let takes = isPinned && place.panelRoom - wanted >= Self.least
        isColumn = panel != nil && takes
        place.give(panel == nil ? 0 : wanted + (takes ? 0 : Self.gap), isColumn: takes)
        // One that is leaving stays as it was.
        guard panel != nil else { return }
        let foot = place.panelFoot.frame, safe = area.safeAreaInsets.top
        let meets = !isColumn && place.isPanelFootShown && foot.maxX + Self.gap > area.bounds.width - Self.gap - wanted
        set(end, isColumn ? 0 : -Self.gap)
        set(top, isColumn ? 0 : safe + 4)
        set(bottom, isColumn ? 0 : meets ? -(foot.maxY + Self.gap) : -Self.gap)
        if let insideTop { set(insideTop, isColumn ? max(safe, 12) + 4 : 12) }
        glass.cornerRadius = isColumn ? 0 : 18
        shade.corners = isColumn ? 0 : 18
        line.isHidden = !isColumn
        tint()
    }

    private func set(_ constraint: NSLayoutConstraint, _ value: CGFloat) { if constraint.constant != value { constraint.constant = value } }

    private func drag(to x: CGFloat) {
        guard let area = place?.panelArea else { return }
        let width = area.bounds.width - (isColumn ? 0 : Self.gap) - area.convert(NSPoint(x: x, y: 0), from: nil).x
        Settings.shared.set("Player.SidebarWidth", Double(min(max(width, 300), 560).rounded()))
    }

    private func tint() {
        let page = Theme.page(Player.shared.accent, dark: Theme.isDark(view), setting: "Look.SidebarTint") ?? .windowBackgroundColor
        let colour = page.withAlphaComponent(isColumn || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.86)
        if shade.colour != colour { shade.colour = colour }
    }

    // MARK: Putting it away

    private var goesByItself: Bool { panel != nil && !isPinned && Settings.shared.bool("Player.SidebarLightDismiss") }

    private func listen() {
        if goesByItself, monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window === self.view.window else { return }
                    self.clicked(at: event.locationInWindow)
                    if self.panel == nil { self.clickedAway = event.timestamp }
                }
                return event
            }
        } else if !goesByItself, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// The controls have the buttons that open it, so a click there is none elsewhere.
    func clicked(at point: NSPoint) {
        guard goesByItself, let foot = place?.panelFoot, ![view, foot].contains(where: { $0.bounds.contains($0.convert(point, from: nil)) }) else { return }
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
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { cancel() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dressed() }
}
