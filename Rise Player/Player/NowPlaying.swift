import AppKit
import Combine

/// The whole window given to what is playing: a cover, a video or a visualiser, with the controls under it.
final class NowPlayingViewController: NSViewController, PanelHost {
    enum Panel { case queue, lyrics }

    private let player = Player.shared
    private let settings = Settings.shared
    private let background = FillView()
    private let wash = GradientView()
    private let video = VideoView()
    private var visualiser: VisualiserView?
    private let topShade = GradientView()
    private let bottomShade = GradientView()
    private let stage = CoverStage()
    private let heading = label("", 15, .semibold, .white)
    private let subtitles = SubtitleView()
    private let flash = ActionFlash()
    private let controls = TransportBar()
    private let close = IconButton("chevron.down", "Close Now Playing") { RootViewController.current?.hidePlayer() }
    private let skipIntro = ActionButton(title: "Skip Intro", image: symbol("forward.end.alt.fill", 13)) { Player.shared.skipIntro() }
    private let side = NSView()
    private let sideShade = FillView()
    private var sideWidth: NSLayoutConstraint!
    private var videoEnd: [NSLayoutConstraint] = []
    private(set) var panel: Panel? { didSet { controls.panel = panel } }
    private var panelController: NSViewController?
    private var hideTimer: Timer?
    private var controlsShown = true
    private var isCursorHidden = false
    private var follow: Set<AnyCancellable> = []
    /// What was open beside the last page, for when it is pinned.
    private static var lastPanel: Panel?

    private var isVideo: Bool { player.now?.isVideo ?? false }
    private var showsVisualiser: Bool { !isVideo && settings.bool("Player.VisualiserMode") && Hearing.isWanted }
    /// The picture has the whole page, and the controls lie over it.
    private var isCinema: Bool { isVideo || showsVisualiser }
    private var isFullScreen: Bool { view.window?.styleMask.contains(.fullScreen) ?? false }
    private var isPinned: Bool { settings.bool("Player.SidebarPinned") }

    /// Where the cover is on the screen.
    var coverFrame: NSRect? {
        guard let window = view.window, !isCinema else { return nil }
        return window.convertToScreen(stage.convert(stage.coverFrame, to: nil))
    }

    override func loadView() {
        view = StageView(self)
        view.wantsLayer = true
        background.colour = .windowBackgroundColor
        view.add(background, wash, video, topShade, bottomShade, stage, subtitles, flash, side, controls, skipIntro, close, heading)
        for part in [background, wash] { part.fill(view) }
        let area = view.safeAreaLayoutGuide
        sideWidth = side.widthAnchor.constraint(equalToConstant: 0)
        side.clipsToBounds = true
        skipIntro.bezelStyle = .push
        skipIntro.controlSize = .large
        skipIntro.imagePosition = .imageLeading
        skipIntro.appearance = NSAppearance(named: .darkAqua)
        skipIntro.isHidden = true

        topShade.colours = [.black.withAlphaComponent(0.65), .clear]
        videoEnd = [video.trailingAnchor.constraint(equalTo: view.trailingAnchor), video.trailingAnchor.constraint(equalTo: side.leadingAnchor)]
        // Beside an open panel, which would cover their end.
        let free = NSLayoutGuide()
        view.addLayoutGuide(free)
        activate(free.leadingAnchor.constraint(equalTo: view.leadingAnchor), free.trailingAnchor.constraint(equalTo: side.leadingAnchor))
        subtitles.bottom = subtitles.bottomAnchor.constraint(equalTo: video.bottomAnchor, constant: -40)
        activate(videoEnd[0], side.topAnchor.constraint(equalTo: view.topAnchor), side.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 side.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8), sideWidth,
                 controls.leadingAnchor.constraint(equalTo: view.leadingAnchor), controls.trailingAnchor.constraint(equalTo: view.trailingAnchor), controls.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 stage.topAnchor.constraint(equalTo: area.topAnchor), stage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 stage.trailingAnchor.constraint(equalTo: side.leadingAnchor), stage.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
                 video.topAnchor.constraint(equalTo: view.topAnchor), video.leadingAnchor.constraint(equalTo: view.leadingAnchor), video.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 topShade.topAnchor.constraint(equalTo: view.topAnchor), topShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 topShade.trailingAnchor.constraint(equalTo: view.trailingAnchor), topShade.heightAnchor.constraint(equalToConstant: 110),
                 bottomShade.bottomAnchor.constraint(equalTo: view.bottomAnchor), bottomShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 bottomShade.trailingAnchor.constraint(equalTo: view.trailingAnchor), bottomShade.heightAnchor.constraint(equalToConstant: 200),
                 subtitles.bottom, subtitles.centerXAnchor.constraint(equalTo: free.centerXAnchor), subtitles.widthAnchor.constraint(lessThanOrEqualTo: free.widthAnchor, multiplier: 0.86),
                 flash.centerXAnchor.constraint(equalTo: video.centerXAnchor), flash.centerYAnchor.constraint(equalTo: video.centerYAnchor),
                 skipIntro.trailingAnchor.constraint(equalTo: side.leadingAnchor, constant: -28), skipIntro.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -16),
                 close.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 88), close.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
                 heading.centerYAnchor.constraint(equalTo: close.centerYAnchor), heading.leadingAnchor.constraint(equalTo: close.trailingAnchor, constant: 10),
                 heading.trailingAnchor.constraint(lessThanOrEqualTo: side.leadingAnchor, constant: -24))
        bind()
        if isPinned, let last = Self.lastPanel { show(last) }
    }

    private func bind() {
        player.$now.receive(on: RunLoop.main).sink { [weak self] now in if let now { self?.show(now) } }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.tint() }.store(in: &follow)
        player.$subtitles.receive(on: RunLoop.main).sink { [weak self] lines in self?.subtitles.show(lines) }.store(in: &follow)
        player.$offersSkip.receive(on: RunLoop.main).sink { [weak self] offers in self?.skipIntro.isHidden = !offers }.store(in: &follow)
        player.$isPlaying.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] playing in
            guard let self else { return }
            // Shows for a moment what was done, also when the controls are not there.
            if isVideo, !player.isBusy { flash.show(playing ? "play.fill" : "pause.fill") }
            wake()
        }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, let key = note.object as? String else { return }
            if key.hasPrefix("Subtitle.") { subtitles.restyle() }
            if key.hasPrefix("Player.Controls.") { wake() }
            if key.hasPrefix("Look.") || key == "Player.AccentColour" { tint() }
            if ["Player.VisualiserMode", "Look.Glow"].contains(key), let now = player.now { show(now) }
            if key.hasPrefix("Player.Sidebar") { arrangeSide() }
        }.store(in: &follow)
    }

    private func show(_ now: NowPlaying) {
        let cinema = isCinema
        heading.stringValue = [now.title, now.isVideo ? "" : now.artist].filter { !$0.isEmpty }.joined(separator: " – ")
        stage.show(now)
        for part in [topShade, bottomShade, heading] as [NSView] { part.isHidden = !cinema }
        for part in [video, subtitles, flash] as [NSView] { part.isHidden = !now.isVideo }
        stage.isHidden = cinema
        showVisualiser()
        if now.isVideo, panel == .lyrics { show(nil) }
        // Over a picture everything is as in the dark.
        let look = cinema ? NSAppearance(named: .darkAqua) : nil
        for part in [controls, close, side] as [NSView] { part.appearance = look }
        player.screen?.show(now.isVideo)
        tint()
        wake()
    }

    private func showVisualiser() {
        if showsVisualiser, visualiser == nil {
            let made = VisualiserView()
            view.addSubview(made, positioned: .above, relativeTo: video)
            made.translatesAutoresizingMaskIntoConstraints = false
            made.fill(view)
            visualiser = made
        } else if !showsVisualiser, let visualiser {
            visualiser.removeFromSuperview()
            self.visualiser = nil
        }
    }

    fileprivate func tint() {
        let dark = isCinema || Theme.isDark(view)
        let page = Theme.page(player.accent, dark: dark, setting: "Look.PlayingTint")
        background.colour = isCinema ? .black : page ?? .windowBackgroundColor
        wash.isHidden = isCinema || page == nil
        wash.colours = [Theme.accent.withAlphaComponent(0.28), Theme.accent.withAlphaComponent(0.05)]
        let bar = isVideo ? Theme.page(player.accent, dark: true, setting: "Look.VideoTint") : nil
        bottomShade.colours = [.clear, (bar ?? .black).withAlphaComponent(bar == nil ? 0.8 : 0.92)]
        let panel = Theme.page(player.accent, dark: dark, setting: "Look.SidebarTint")
        sideShade.colour = isCinema ? (panel ?? .black).withAlphaComponent(0.88) : panel ?? NSColor(name: nil) { look in
            .black.withAlphaComponent(look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.18 : 0.05)
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        subtitles.fit(video.bounds.height)
        if panel != nil { sideWidth.constant = wantedSide }
    }

    // MARK: The side

    private var wantedSide: CGFloat {
        let chosen = CGFloat(settings.int("Player.SidebarWidth"))
        let most = max(view.bounds.width * 0.5, 300)
        return min(max(chosen > 1 ? chosen : view.bounds.width * 0.34, 300), min(most, 560))
    }

    func toggle(_ panel: Panel) { show(self.panel == panel ? nil : panel) }

    func show(_ new: Panel?) {
        if new == .lyrics, isVideo { return }
        panelController?.view.removeFromSuperview()
        panelController?.removeFromParent()
        panelController = nil
        side.subviews.forEach { $0.removeFromSuperview() }
        panel = new
        Self.lastPanel = new
        if let new {
            let shut = { [weak self] in self?.show(nil) ?? () }
            let made: NSViewController = new == .queue ? QueuePanel(close: shut) : LyricsPanel(close: shut)
            panelController = made
            addChild(made)
            let edge = SideEdge { [weak self] at in self?.dragSide(to: at) }
            side.add(sideShade, made.view, edge)
            sideShade.fill(side)
            activate(made.view.topAnchor.constraint(equalTo: side.topAnchor, constant: 44), made.view.bottomAnchor.constraint(equalTo: side.bottomAnchor),
                     made.view.leadingAnchor.constraint(equalTo: side.leadingAnchor), made.view.trailingAnchor.constraint(equalTo: side.trailingAnchor),
                     edge.leadingAnchor.constraint(equalTo: side.leadingAnchor), edge.topAnchor.constraint(equalTo: side.topAnchor), edge.bottomAnchor.constraint(equalTo: side.bottomAnchor), edge.widthAnchor.constraint(equalToConstant: 7))
        }
        arrangeSide()
        wake()
    }

    /// A pinned panel has a place of its own, and any other lies over the video.
    private func arrangeSide() {
        sideWidth.constant = panel == nil ? 0 : wantedSide
        videoEnd.forEach { $0.isActive = false }
        videoEnd[isPinned && panel != nil ? 1 : 0].isActive = true
        view.needsLayout = true
    }

    private func dragSide(to x: CGFloat) {
        let width = view.bounds.width - view.convert(NSPoint(x: x, y: 0), from: nil).x
        settings.set("Player.SidebarWidth", Double(min(max(width, 300), 560).rounded()))
    }

    // MARK: Controls that hide

    /// Shows the controls, and over a picture hides them again after a while.
    func wake() {
        hideTimer?.invalidate()
        hideTimer = nil
        showCursor()
        setControls(shown: true)
        let seconds = settings.int("Player.Controls.DismissSeconds")
        guard canHide, seconds > 0 else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: Double(seconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.rest() }
        }
    }

    private var canHide: Bool {
        (isCinema || isFullScreen) && panel == nil && (player.isPlaying || !settings.bool("Player.Controls.ShowWhenPaused")) && !player.offersSkip
    }

    private func rest() {
        guard canHide, let window = view.window else { return }
        let at = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if window.isKeyWindow, controls.frame.contains(at) || close.frame.contains(at) { return wake() }
        setControls(shown: false)
        if view.bounds.contains(at), window.isKeyWindow, !isCursorHidden { NSCursor.hide(); isCursorHidden = true }
    }

    fileprivate func pointerLeft() {
        // The buttons of the page tell of leaving it too.
        guard let window = view.window, !view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        showCursor()
        if settings.int("Player.Controls.DismissSeconds") == -1, canHide { setControls(shown: false) }
    }

    private func showCursor() { if isCursorHidden { NSCursor.unhide(); isCursorHidden = false } }

    private func setControls(shown: Bool) {
        subtitles.lift(shown && isVideo ? 120 : 0)
        guard controlsShown != shown else { return }
        controlsShown = shown
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isOn ? 0.25 : 0
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                view.window?.standardWindowButton(kind)?.animator().alphaValue = shown ? 1 : 0
            }
            for part in [controls, close, heading, topShade, bottomShade] as [NSView] { part.animator().alphaValue = shown ? 1 : 0 }
        }
    }

    var showsControls: Bool { controlsShown }

    func fullScreenChanged() {
        controls.refresh()
        wake()
    }

    func willLeave() {
        hideTimer?.invalidate()
        setControls(shown: true)
        showCursor()
        follow = []
        // One of them at a time takes the pictures.
        video.isHidden = true
        visualiser?.removeFromSuperview()
        visualiser = nil
        player.screen?.show(false)
    }

    // MARK: Clicks on the picture

    private var clickTask: DispatchWorkItem?
    private var pressedAt: NSPoint?
    private var lastDrag: (at: NSPoint, time: TimeInterval)?
    private var speed = CGVector.zero
    private var isDragging = false

    /// A place on the video as parts of its picture, from its top left.
    private func share(_ event: NSEvent) -> CGPoint? {
        let at = video.convert(event.locationInWindow, from: nil), size = player.videoSize
        guard size.width > 0, video.bounds.contains(at) else { return nil }
        let scale = min(video.bounds.width / size.width, video.bounds.height / size.height)
        let shown = CGSize(width: size.width * scale, height: size.height * scale)
        let x = (at.x - (video.bounds.width - shown.width) / 2) / shown.width, y = 1 - (at.y - (video.bounds.height - shown.height) / 2) / shown.height
        return (0 ... 1).contains(x) && (0 ... 1).contains(y) ? CGPoint(x: x, y: y) : nil
    }

    private var isInDiscMenu: Bool {
        guard isVideo, let path = player.now?.path, Core.source(of: path).disc else { return false }
        return (player.engine?.call("disc") as? JSON)?["inMenu"] as? Bool ?? false
    }

    private func point(_ event: NSEvent, click: Bool) -> Bool {
        guard isInDiscMenu, let at = share(event) else { return false }
        player.engine?.call("pointInDiscMenu", ["x": at.x, "y": at.y, "click": click])
        return true
    }

    /// The arrow keys, for a menu of a disc.
    func pressed(_ event: NSEvent) -> Bool {
        let keys: [UInt16: String] = [123: "left", 124: "right", 125: "down", 126: "up", 36: "select", 76: "select", 51: "prev"]
        guard let key = keys[event.keyCode], isInDiscMenu else { return false }
        player.engine?.call("pressInDiscMenu", ["key": key])
        return true
    }

    fileprivate func moved(_ event: NSEvent) {
        wake()
        if player.now.map({ Core.source(of: $0.path).disc }) == true { _ = point(event, click: false) }
    }

    fileprivate func down(_ event: NSEvent) {
        wake()
        pressedAt = event.locationInWindow
        isDragging = false
        speed = .zero
        lastDrag = (event.locationInWindow, event.timestamp)
    }

    fileprivate func dragged(_ event: NSEvent) {
        guard let from = pressedAt else { return }
        let at = event.locationInWindow
        if !isDragging {
            guard hypot(at.x - from.x, at.y - from.y) > 4 else { return }
            isDragging = true
            guard isVideo, LookAround.shared.isOn else { pressedAt = nil; view.window?.performDrag(with: event); return }
            NSCursor.closedHand.push()
        }
        guard let last = lastDrag else { return }
        let across = at.x - last.at.x, down = last.at.y - at.y, time = max(event.timestamp - last.time, 0.001)
        LookAround.shared.drag(across: across, down: down, width: video.bounds.width)
        speed = CGVector(dx: across / time, dy: down / time)
        lastDrag = (at, event.timestamp)
    }

    fileprivate func up(_ event: NSEvent) {
        defer { pressedAt = nil; isDragging = false }
        guard pressedAt != nil else { return }
        if isDragging {
            NSCursor.pop()
            if let last = lastDrag, event.timestamp - last.time < 0.05, hypot(speed.dx, speed.dy) > 60 {
                LookAround.shared.toss(across: speed.dx * 0.18, down: speed.dy * 0.18, width: video.bounds.width)
            }
            return
        }
        if panel != nil, !isPinned, settings.bool("Player.SidebarLightDismiss") { return show(nil) }
        clicked(event)
    }

    private func clicked(_ event: NSEvent) {
        guard isVideo, !point(event, click: true) else { return }
        clickTask?.cancel()
        if event.clickCount == 2 {
            switch settings.string("Player.VideoDoubleClick") {
            case "FullScreen": view.window?.toggleFullScreen(nil)
            case "Skip":
                let forward = view.convert(event.locationInWindow, from: nil).x > video.frame.midX
                player.skip(forward: forward)
                flash.show(forward ? "goforward" : "gobackward")
            default: break
            }
        } else if event.clickCount == 1, settings.string("Player.VideoClick") == "PlayPause" {
            // Waits to see whether it is the first of two.
            let task = DispatchWorkItem { Player.shared.togglePause() }
            clickTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: task)
        }
    }

    fileprivate func wheel(_ event: NSEvent) {
        let look = LookAround.shared
        guard isVideo, look.isOn else { return Wheel.turned(event) }
        if !event.modifierFlags.intersection([.command, .control]).isEmpty {
            look.widen((event.scrollingDeltaY > 0 ? -8 : 8) * (event.hasPreciseScrollingDeltas ? min(abs(event.scrollingDeltaY) / 30, 1) : 1))
        } else if event.hasPreciseScrollingDeltas {
            look.drag(across: event.scrollingDeltaX * 0.8, down: event.scrollingDeltaY * 0.8, width: video.bounds.width)
        } else {
            Wheel.turned(event)
        }
    }

    fileprivate func pinched(_ event: NSEvent) { if isVideo, LookAround.shared.isOn { LookAround.shared.pinch(1 + event.magnification) } }
    fileprivate var hasHand: Bool { isVideo && LookAround.shared.isOn }
    fileprivate func menu() -> NSMenu { controls.menu(all: true) }
}

/// Hears the pointer for the whole page, and keeps it from what is under the page.
private final class StageView: NSView {
    private weak var controller: NowPlayingViewController?

    init(_ controller: NowPlayingViewController) {
        self.controller = controller
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); controller?.tint() }
    override func mouseMoved(with event: NSEvent) { controller?.moved(event) }
    override func mouseEntered(with event: NSEvent) { controller?.wake() }
    override func mouseExited(with event: NSEvent) { controller?.pointerLeft() }
    override func mouseDown(with event: NSEvent) { controller?.down(event) }
    override func mouseUp(with event: NSEvent) { controller?.up(event) }
    override func mouseDragged(with event: NSEvent) { controller?.dragged(event) }
    override func scrollWheel(with event: NSEvent) { controller?.wheel(event) }
    override func magnify(with event: NSEvent) { controller?.pinched(event) }
    override func menu(for event: NSEvent) -> NSMenu? { controller?.menu() }
    override func cursorUpdate(with event: NSEvent) { controller?.hasHand == true ? NSCursor.openHand.set() : super.cursorUpdate(with: event) }
}

/// The edge of the panel at the side, to drag it wider.
final class SideEdge: NSView {
    private let moved: (CGFloat) -> Void

    init(_ moved: @escaping (CGFloat) -> Void) {
        self.moved = moved
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { moved(event.locationInWindow.x) }
}

extension NSLayoutConstraint {
    func with(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
