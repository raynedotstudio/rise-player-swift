import AppKit
import Combine

/// The whole window given to what is playing: a cover, a video or a visualiser, with the controls under it.
final class NowPlayingViewController: NSViewController, PanelHost {
    enum Panel {
        case queue, lyrics, settings, video

        /// Whether there is anything to show in it now.
        @MainActor var applies: Bool {
            let now = Player.shared.now
            return switch self {
            case .queue: now != nil
            case .lyrics: now?.isVideo == false && Extensions.shared.has(.lyrics)
            case .settings: true
            case .video: now?.isVideo == true
            }
        }
    }

    private let player = Player.shared
    private let settings = Settings.shared
    private let background = FillView()
    private let wash = GradientView()
    private let video = VideoView()
    private var visualiser: NSView?
    private let topShade = GradientView()
    private let bottomShade = GradientView()
    private let stage = CoverStage()
    private let heading = label("", 15, .semibold, .white)
    private let subtitles = SubtitleView()
    private let flash = ActionFlash()
    private let controls = TransportBar()
    /// What the window's toolbar has over this page. In full screen there is none, and they are here.
    private let corner = GlassView()
    private let pop = IconButton("pip.enter", "Open pop-out player") { Commands.run("compactOverlay") }
    private let skipIntro = ActionButton(title: "Skip Intro", image: symbol("forward.end.alt.fill", 13)) { Player.shared.skipIntro() }
    private let card = TrackCard()
    private let side = HubPanel()
    /// What a pinned panel leaves, and what any panel leaves in sight.
    private let room = NSLayoutGuide(), sight = NSLayoutGuide()
    private var roomEnd: NSLayoutConstraint!, sightEnd: NSLayoutConstraint!
    private var cardBottom: NSLayoutConstraint!
    /// Beside the buttons of the toolbar.
    private var headingStart: NSLayoutConstraint!
    private static let besideTools: CGFloat = 190, besideCorner: CGFloat = 112
    var panel: Panel? { side.panel }
    /// From the cover, at 0, to the visualiser, at 1.
    private var way: Way!
    private var flyer: FlyingCover?
    private var hideTimer: Timer?
    private var controlsShown = true
    private var isCursorHidden = false
    private var follow: Set<AnyCancellable> = []

    private var isVideo: Bool { player.now?.isVideo ?? false }
    private var showsVisualiser: Bool { !isVideo && settings.bool("Player.VisualiserMode") && Hearing.isWanted && isMoving && Extensions.shared.has(.visualiser) }
    /// Music plays. With nothing to hear there is nothing to see of it, and the cover has its place back.
    private var isMoving = Player.shared.isPlaying || Player.shared.isBusy
    private var stopping: Task<Void, Never>?
    /// The picture has the whole page, and the controls lie over it.
    private var isCinema: Bool { isVideo || showsVisualiser }
    private var isFullScreen: Bool { view.window?.styleMask.contains(.fullScreen) ?? false }

    /// While the cover flies between the bar and this page, neither of its places has it.
    var isCoverAway = false { didSet { show(way: way.at) } }

    /// Where the cover is on the screen.
    var coverFrame: NSRect? {
        guard let window = view.window, let frame = flight.frame else { return nil }
        return window.convertToScreen(frame)
    }

    /// The cover as it is shown now, for the one that flies here from the bar and back.
    var flight: (view: NSView?, frame: NSRect?, corners: CGFloat) {
        guard !isVideo else { return (nil, nil, 0) }
        if way.end == 1 { return (card.cover, card.cover.convert(card.cover.bounds, to: nil), TrackCard.corners) }
        return (stage.picture, stage.convert(stage.coverFrame, to: nil), Theme.coverCorners(stage.coverFrame.width))
    }

    override func loadView() {
        view = StageView(self)
        view.wantsLayer = true
        background.colour = .windowBackgroundColor
        way = Way(step: { [weak self] in self?.show(way: $0) }, done: { [weak self] in self?.arrived($0) })
        view.add(background, wash, video, topShade, bottomShade, stage, card, subtitles, flash, controls, skipIntro, corner, heading)
        for part in [background, wash] { part.fill(view) }
        let area = view.safeAreaLayoutGuide
        skipIntro.bezelStyle = .push
        skipIntro.controlSize = .large
        skipIntro.imagePosition = .imageLeading
        skipIntro.appearance = NSAppearance(named: .darkAqua)
        skipIntro.isHidden = true

        let pair = stack(.horizontal, 2, [IconButton("xmark", "Close Now Playing") { RootViewController.current?.hidePlayer() }, pop])
        let inside = NSView()
        inside.add(pair)
        pair.fill(inside, 3)
        corner.cornerRadius = 20
        corner.show(inside)
        corner.isHidden = true

        topShade.colours = [.black.withAlphaComponent(0.65), .clear]
        [room, sight].forEach(view.addLayoutGuide)
        roomEnd = room.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        sightEnd = sight.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        headingStart = heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.besideTools)
        cardBottom = card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24)
        activate(roomEnd, sightEnd, room.leadingAnchor.constraint(equalTo: view.leadingAnchor), sight.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24), cardBottom, card.trailingAnchor.constraint(lessThanOrEqualTo: sight.trailingAnchor, constant: -24))
        subtitles.bottom = subtitles.bottomAnchor.constraint(equalTo: video.bottomAnchor, constant: -40)
        activate(video.trailingAnchor.constraint(equalTo: room.trailingAnchor),
                 controls.leadingAnchor.constraint(equalTo: view.leadingAnchor), controls.trailingAnchor.constraint(equalTo: room.trailingAnchor), controls.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 stage.topAnchor.constraint(equalTo: area.topAnchor), stage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 stage.trailingAnchor.constraint(equalTo: sight.trailingAnchor), stage.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
                 video.topAnchor.constraint(equalTo: view.topAnchor), video.leadingAnchor.constraint(equalTo: view.leadingAnchor), video.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 topShade.topAnchor.constraint(equalTo: view.topAnchor), topShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 topShade.trailingAnchor.constraint(equalTo: view.trailingAnchor), topShade.heightAnchor.constraint(equalToConstant: 110),
                 bottomShade.bottomAnchor.constraint(equalTo: view.bottomAnchor), bottomShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 bottomShade.trailingAnchor.constraint(equalTo: view.trailingAnchor), bottomShade.heightAnchor.constraint(equalToConstant: 200),
                 subtitles.bottom, subtitles.centerXAnchor.constraint(equalTo: sight.centerXAnchor), subtitles.widthAnchor.constraint(lessThanOrEqualTo: sight.widthAnchor, multiplier: 0.86),
                 flash.centerXAnchor.constraint(equalTo: video.centerXAnchor), flash.centerYAnchor.constraint(equalTo: video.centerYAnchor),
                 skipIntro.trailingAnchor.constraint(equalTo: sight.trailingAnchor, constant: -28), skipIntro.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -16),
                 corner.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18), corner.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
                 headingStart, heading.centerYAnchor.constraint(equalTo: view.topAnchor, constant: 26),
                 heading.trailingAnchor.constraint(lessThanOrEqualTo: sight.trailingAnchor, constant: -24))
        card.isHidden = true
        side.attach(to: self, of: self)
        side.changed = { [weak self] in
            guard let self else { return }
            controls.panel = side.panel
            wake()
        }
        bind()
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
            musicMoves(playing)
            wake()
        }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, let key = note.object as? String else { return }
            if key.hasPrefix("Subtitle.") { subtitles.restyle() }
            if key.hasPrefix("Player.Controls.") { wake() }
            if key.hasPrefix("Look.") || key == "Player.AccentColour" { tint() }
            if ["Player.VisualiserMode", "Look.Glow"].contains(key), let now = player.now { show(now) }
        }.store(in: &follow)
        // What flies here from the bar has to know where the cover is before any of these has told of it.
        if let now = player.now { show(now) }
    }

    /// It stops only once it has for a moment, as it also does between two songs.
    private func musicMoves(_ playing: Bool) {
        stopping?.cancel()
        stopping = nil
        if playing {
            guard !isMoving else { return }
            isMoving = true
            if let now = player.now { show(now) }
            return
        }
        stopping = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                if !player.isPlaying, !player.isBusy { break }
            } while self?.player.isPlaying == false
            guard let self, !player.isPlaying, isMoving else { return }
            isMoving = false
            if let now = player.now { show(now) }
        }
    }

    private func show(_ now: NowPlaying) {
        let cinema = isCinema, animated = isPlaced && !now.isVideo
        heading.stringValue = [now.title, now.isVideo ? "" : now.artist].filter { !$0.isEmpty }.joined(separator: " – ")
        stage.show(now)
        card.show(now)
        // The card has the names already.
        heading.isHidden = !now.isVideo
        for part in [video, subtitles, flash] as [NSView] { part.isHidden = !now.isVideo }
        showVisualiser(animated)
        if now.isVideo {
            for part in [topShade, bottomShade] { part.isHidden = false }
        }
        // Over a picture everything is as in the dark.
        let look = cinema ? NSAppearance(named: .darkAqua) : nil
        for part in [controls, corner, card, side.view, titleBar].compactMap({ $0 }) where part.appearance != look {
            if animated, part !== titleBar { Motion.crossfade(part, seconds: 0.3) }
            part.appearance = look
        }
        player.screen?.show(now.isVideo)
        tint()
        wake()
    }

    // MARK: Between the cover and the visualiser

    /// Not before it has been on the screen, or it would open with a flight.
    private var isPlaced: Bool { view.window != nil && view.bounds.width > 0 && hasAppeared }
    private var hasAppeared = false
    override func viewDidAppear() {
        super.viewDidAppear()
        hasAppeared = true
        placeCorner()
        // It has a window only now, whose title bar is to suit the page too.
        if isCinema { titleBar?.appearance = NSAppearance(named: .darkAqua) }
    }

    /// The top of the window, with its buttons and those of this page.
    private var titleBar: NSView? { view.window?.standardWindowButton(.closeButton)?.superview }

    private func placeCorner() {
        corner.isHidden = !isFullScreen
        headingStart.constant = isFullScreen ? Self.besideCorner : Self.besideTools
    }

    private func showVisualiser(_ animated: Bool) {
        let end: Double = showsVisualiser ? 1 : 0
        if end == 1, visualiser == nil, let made = Extensions.shared.make(.visualiser) as? NSView {
            view.addSubview(made, positioned: .above, relativeTo: video)
            made.translatesAutoresizingMaskIntoConstraints = false
            activate(made.topAnchor.constraint(equalTo: view.topAnchor), made.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                     made.leadingAnchor.constraint(equalTo: view.leadingAnchor), made.trailingAnchor.constraint(equalTo: room.trailingAnchor))
            made.alphaValue = 0
            visualiser = made
        }
        // It is where it belongs or on its way there, and only what is shown there may be another kind.
        guard end != way.end || !animated else { return show(way: way.at) }
        if animated, Motion.isOn, flyer == nil {
            view.layoutSubtreeIfNeeded()
            let made = FlyingCover(stage.image ?? card.cover.image)
            view.addSubview(made, positioned: .above, relativeTo: card)
            flyer = made
        }
        way.go(to: end, in: view, animated: animated)
    }

    /// The cover goes to its place in the card, and everything else fades on its part of the way. It can be turned round at any point.
    private func show(way at: Double) {
        let isVideo = isVideo
        // Nothing of the page with the cover is there any more at the end of the way, whatever still happens to its parts.
        stage.isHidden = isVideo || at >= 1
        func level(_ from: Double, _ to: Double) -> CGFloat { CGFloat(Motion.part(at, from, to)) }
        visualiser?.alphaValue = level(0, 0.9)
        card.isHidden = isVideo || at < 0.3
        card.alphaValue = level(0.4, 0.95)
        stage.fade(words: 1 - level(0, 0.45), glow: 1 - level(0, 0.5))
        if !isVideo {
            for part in [topShade, bottomShade] {
                part.isHidden = at == 0
                if controlsShown { part.alphaValue = level(0, 0.9) }
            }
        }
        // There is only ever one cover: in one of its two places, or on its way between them or to the bar.
        let flies = flyer != nil && at > 0 && at < 1 && !isCoverAway
        flyer?.isHidden = !flies
        for cover in [card.cover, stage.picture] { cover.alphaValue = flies || isCoverAway ? 0 : 1 }
        if flies, let flyer {
            let from = stage.convert(stage.coverFrame, to: view), to = card.cover.convert(card.cover.bounds, to: view)
            flyer.place(from, to, corners: (Theme.coverCorners(from.width), TrackCard.corners), at)
        }
    }

    private func arrived(_ end: Double) {
        flyer?.removeFromSuperview()
        flyer = nil
        guard end == 0 else { return }
        visualiser?.removeFromSuperview()
        visualiser = nil
    }

    fileprivate func tint() {
        let dark = isCinema || Theme.isDark(view)
        let page = Theme.page(player.accent, dark: dark, setting: "Look.PlayingTint")
        background.colour = isCinema ? .black : page ?? .windowBackgroundColor
        wash.isHidden = isCinema || page == nil
        wash.colours = [Theme.accent.withAlphaComponent(0.28), Theme.accent.withAlphaComponent(0.05)]
        let bar = isVideo ? Theme.page(player.accent, dark: true, setting: "Look.VideoTint") : nil
        bottomShade.colours = [.clear, (bar ?? .black).withAlphaComponent(bar == nil ? 0.8 : 0.92)]
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        subtitles.fit(video.bounds.height)
        placeCard()
    }

    // MARK: The side

    func toggle(_ panel: Panel) { show(self.panel == panel ? nil : panel) }

    func show(_ new: Panel?, animated: Bool = true) {
        side.show(new, animated: animated)
        wake()
    }

    /// Over the controls while they are there, and in the corner once they have gone.
    private func placeCard(animated: Bool = false) {
        let wanted = -(controlsShown ? controls.frame.height + 14 : 24)
        guard cardBottom.constant != wanted else { return }
        let was = card.convert(card.bounds, to: nil)
        cardBottom.constant = wanted
        guard animated, !card.isHidden else { return }
        view.layoutSubtreeIfNeeded()
        Motion.glide(card, from: was)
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
        (isCinema || isFullScreen) && (panel == nil || side.isColumn) && (player.isPlaying || !settings.bool("Player.Controls.ShowWhenPaused")) && !player.offersSkip && view.window?.attachedSheet == nil && !AirPlay.shared.isOpen
    }

    private func rest() {
        guard canHide, let window = view.window else { return }
        let at = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if window.isKeyWindow, controls.frame.contains(at) || corner.frame.contains(at) && !corner.isHidden || !isFullScreen && at.y > view.bounds.height - 52 && at.x < Self.besideTools || panel != nil && side.view.frame.contains(at) { return wake() }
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
        guard controlsShown != shown else { return subtitles.lift(shown && isVideo ? 120 : 0) }
        controlsShown = shown
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isOn ? 0.25 : 0
            titleBar?.animator().alphaValue = shown ? 1 : 0
            for part in [controls, corner, heading, topShade, bottomShade] as [NSView] { part.animator().alphaValue = shown ? 1 : 0 }
            // Never over each other: the words move out of the way first, and come back once there is room.
            subtitles.lift(shown && isVideo ? 120 : 0, animated: Motion.isOn, after: shown ? 0 : 0.2)
        }
        placeCard(animated: true)
    }

    var showsControls: Bool { controlsShown }

    func fullScreenChanged() {
        placeCorner()
        controls.refresh()
        wake()
    }

    func willLeave() {
        hideTimer?.invalidate()
        setControls(shown: true)
        titleBar?.appearance = nil
        showCursor()
        stopping?.cancel()
        follow = []
        // One of them at a time takes the pictures.
        video.isHidden = true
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
        // That click has put the panel away already.
        if side.clickedAway == event.timestamp { pressedAt = nil }
        lastDrag = (event.locationInWindow, event.timestamp)
        // Taking hold stops a picture that still glides.
        if hasHand { LookAround.shared.drag(across: 0, down: 0, width: video.bounds.width) }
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
        // Evened out, as a mouse tells of its moves in uneven steps.
        speed = CGVector(dx: speed.dx * 0.6 + across / time * 0.4, dy: speed.dy * 0.6 + down / time * 0.4)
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
            // One click of a wheel, which with Shift goes across.
            let step = { (by: CGFloat) -> CGFloat in by == 0 ? 0 : by > 0 ? 96 : -96 }
            look.scroll(across: step(event.scrollingDeltaX), down: step(event.scrollingDeltaY), width: video.bounds.width)
        }
    }

    fileprivate func pinched(_ event: NSEvent) { if isVideo, LookAround.shared.isOn { LookAround.shared.pinch(1 + event.magnification) } }
    fileprivate var hasHand: Bool { isVideo && LookAround.shared.isOn }
    fileprivate func menu() -> NSMenu { controls.menu(all: true) }
}

extension NowPlayingViewController: PanelPlace {
    var panelArea: NSView { view }
    var panelLid: NSView? { nil }
    var panelRoom: CGFloat { view.bounds.width }
    var panelFoot: NSView { controls }
    var isPanelFootShown: Bool { true }
    var panelMoves: [NSView] { [stage, controls, skipIntro] }

    func give(_ width: CGFloat, isColumn: Bool) {
        // Over a picture, one that is not pinned lies on it as it is.
        let covers = isColumn || !isCinema || isVideo ? width : 0
        if roomEnd.constant != (isColumn ? -width : 0) { roomEnd.constant = isColumn ? -width : 0 }
        if sightEnd.constant != -covers { sightEnd.constant = -covers }
    }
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
