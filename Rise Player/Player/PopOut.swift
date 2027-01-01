import AppKit
import Combine

/// The small player that stays over other windows, on every space. It stands in for the main window, which is away for as long.
@MainActor
final class PopOut: NSObject, NSWindowDelegate {
    static let shared = PopOut()

    private(set) var panel: PopOutPanel?
    private var face: PopOutFace?
    private var follow: Set<AnyCancellable> = []
    private var video = NSSize.zero
    var isShown: Bool { panel != nil }
    /// What is open under it.
    var drawer: NowPlayingViewController.Panel? { face?.open }

    func start() {
        Player.shared.$now.receive(on: RunLoop.main).sink { [weak self] now in
            guard let self, isShown else { return }
            if now == nil { close() } else { fit() }
        }.store(in: &follow)
        Player.shared.$videoSize.receive(on: RunLoop.main).sink { [weak self] size in
            // Between two videos it stays as it is.
            if size.width > 0 { self?.video = size }
            self?.fit()
        }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, let panel, let key = note.object as? String, key.hasPrefix("PopOut.") || key == "Look.PopOutTint" else { return }
            switch key {
            case "PopOut.OnTop": panel.level = level
            case "PopOut.Size": width = usual; fit()
            case "PopOut.Place": if Settings.shared.string(key) != "Last" { place() }
            case "PopOut.X", "PopOut.Y", "PopOut.Width": break
            default: face?.dress()
            }
        }.store(in: &follow)
    }

    func toggle() { isShown ? giveBack() : open() }

    /// The window it is in, for sheets.
    var window: NSWindow? { panel }

    // MARK: Its size

    private var width: CGFloat = 360
    private var usual: CGFloat { ["Small": 300, "Large": 460][Settings.shared.string("PopOut.Size")] ?? 360 }
    private var level: NSWindow.Level { Settings.shared.bool("PopOut.OnTop") ? .floating : .normal }
    private var isVideo: Bool { Player.shared.now?.isVideo ?? false }
    /// How wide what it shows is for its height.
    private var aspect: CGFloat { isVideo && video.width > 0 && video.height > 0 ? min(max(video.width / video.height, 0.4), 3) : isVideo ? 16 / 9 : 1 }
    /// A tall video is narrower, or it would take the whole height of the screen.
    private var narrowing: CGFloat { min(1, aspect).squareRoot() }

    private func size(_ width: CGFloat) -> NSSize {
        let across = (width * narrowing).rounded()
        return NSSize(width: across, height: (across / aspect).rounded() + (face?.drawerHeight ?? 0))
    }

    /// Where it is on its way to, which is where it counts as being.
    private var goal: NSRect?

    private var way: Way?

    /// Goes there from wherever it is by now, also when it was on its way to somewhere else.
    private func move(_ panel: NSPanel, to frame: NSRect, animated: Bool, then: @escaping () -> Void = {}) {
        way?.stop()
        way = nil
        guard animated, Motion.isOn, panel.isVisible, panel.frame != frame, let view = panel.contentView else {
            goal = nil
            panel.setFrame(frame, display: true)
            return then()
        }
        goal = frame
        way = Self.glide(panel, to: frame, in: view) { [weak self] in
            self?.way = nil
            self?.goal = nil
            panel.invalidateShadow()
            then()
        }
    }

    private static func glide(_ panel: NSPanel, to end: NSRect, in view: NSView, then: @escaping () -> Void) -> Way {
        let start = panel.frame
        let way = Way(pull: 18, step: { [weak panel] at in
            let at = CGFloat(at)
            func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * at }
            // The edges that stay where they are do so to the point.
            let left = between(start.minX, end.minX).rounded(), right = between(start.maxX, end.maxX).rounded()
            let low = between(start.minY, end.minY).rounded(), high = between(start.maxY, end.maxY).rounded()
            panel?.setFrame(NSRect(x: left, y: low, width: right - left, height: high - low), display: true)
        }, done: { [weak panel] _ in
            panel?.setFrame(end, display: true)
            then()
        })
        way.go(to: 1, in: view)
        return way
    }

    /// The listener has taken hold of it.
    func held() {
        way?.stop()
        way = nil
        if let goal { panel?.setFrame(goal, display: true) }
        goal = nil
        face?.settle()
    }

    /// Where on its screen it may be, which is anywhere while it is on none.
    private static func room(_ panel: NSPanel) -> NSRect { panel.screen?.visibleFrame ?? NSRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5) }

    /// Keeps the corner it is nearest to where it is.
    func fit(animated: Bool = true) {
        guard let panel, !panel.inLiveResize else { return }
        let size = size(width), old = goal ?? panel.frame, room = Self.room(panel)
        guard size != old.size else { return }
        // What was coming or going under the picture is done with then, or that would keep its old height.
        face?.settle()
        var frame = NSRect(origin: NSPoint(x: old.minX, y: old.maxY - size.height), size: size)
        if old.midX > room.midX { frame.origin.x = old.maxX - size.width }
        if old.midY < room.midY { frame.origin.y = old.minY }
        frame.origin.x = min(max(frame.minX, room.minX), max(room.maxX - frame.width, room.minX))
        frame.origin.y = min(max(frame.minY, room.minY), max(room.maxY - frame.height, room.minY))
        move(panel, to: frame, animated: animated)
    }

    // MARK: The main window, which it stands in for

    private var hidden: NSWindow?
    private var leaving: Any?

    /// Takes the main window away, once that is out of full screen.
    func hideMain() {
        guard isShown, hidden == nil, let window = RootViewController.current?.view.window, window.isVisible, !window.isMiniaturized else { return }
        hidden = window
        guard window.styleMask.contains(.fullScreen) else { return window.orderOut(nil) }
        leaving = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.leaving.map(NotificationCenter.default.removeObserver)
                self?.leaving = nil
                if self?.hidden === window { window.orderOut(nil) }
            }
        }
        window.toggleFullScreen(nil)
    }

    /// `asked` when the listener wants to go on in it, and not when the music has just ended.
    private func showMain(asked: Bool) {
        leaving.map(NotificationCenter.default.removeObserver)
        leaving = nil
        guard let window = hidden else { return }
        hidden = nil
        if !window.isVisible, Motion.isOn {
            window.alphaValue = 0
            window.orderFront(nil)
            Motion.run(0.2, { window.animator().alphaValue = 1 })
        } else {
            window.orderFront(nil)
        }
        guard asked else { return }
        window.makeKey()
        NSApp.activate()
    }

    // MARK: Coming and going

    /// `quietly` leaves it to the caller to show it, and the main window as it is.
    func open(quietly: Bool = false) {
        guard panel == nil, Player.shared.now != nil else { return }
        let settings = Settings.shared, root = RootViewController.current
        let cover = root?.playingFrame
        root?.hidePlayer(animated: false)
        width = usual
        video = Player.shared.videoSize
        // The size it was left at, as long as that is near the one that is chosen.
        let last = CGFloat(settings.int("PopOut.Width"))
        if last > 0 { width = min(max(last, usual * 0.85), usual * 1.25) }

        let panel = PopOutPanel(contentRect: NSRect(origin: .zero, size: size(width)), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        let face = PopOutFace()
        self.panel = panel
        self.face = face
        panel.title = "Pop-Out Player"
        panel.isReleasedWhenClosed = false
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.contentView = face
        panel.delegate = self
        Player.shared.screen?.show(isVideo)
        place(cover)
        SongLyrics.shared.objectWillChange.send()
        guard !quietly else { return }
        // It grows out of the cover that was on the screen, or comes up a little where it goes.
        let end = panel.frame
        if Motion.isOn {
            panel.setFrame(cover.map { Self.square($0, like: end) } ?? end.insetBy(dx: end.width * 0.05, dy: end.height * 0.05), display: true)
            panel.alphaValue = cover == nil ? 0 : 1
        }
        panel.orderFrontRegardless()
        hideMain()
        move(panel, to: end, animated: true)
        Motion.run(0.18, { panel.animator().alphaValue = 1 })
    }

    /// The middle of one place, in the shape of another.
    private static func square(_ place: NSRect, like shape: NSRect) -> NSRect {
        let height = min(place.height, place.width * shape.height / max(shape.width, 1)), width = height * shape.width / max(shape.height, 1)
        return NSRect(x: place.midX - width / 2, y: place.midY - height / 2, width: width, height: height)
    }

    private func place(_ cover: NSRect? = nil) {
        guard let panel, let screen = RootViewController.current?.view.window?.screen ?? .main else { return }
        let settings = Settings.shared, room = screen.visibleFrame.insetBy(dx: 16, dy: 16), size = panel.frame.size
        var chosen = settings.string("PopOut.Place")
        var at = NSPoint(x: room.maxX - size.width, y: room.minY)
        if chosen == "Last", settings.int("PopOut.Width") > 0 {
            at = NSPoint(x: settings.int("PopOut.X"), y: settings.int("PopOut.Y"))
            // The screen it was on may be gone.
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRect(origin: at, size: size).insetBy(dx: 40, dy: 40)) }) { chosen = "BottomRight" }
        } else if chosen == "Cover", let cover {
            at = NSPoint(x: cover.midX - size.width / 2, y: cover.midY - size.height / 2)
        }
        switch chosen {
        case "TopLeft": at = NSPoint(x: room.minX, y: room.maxY - size.height)
        case "TopRight": at = NSPoint(x: room.maxX - size.width, y: room.maxY - size.height)
        case "BottomLeft": at = room.origin
        case "BottomRight": at = NSPoint(x: room.maxX - size.width, y: room.minY)
        default: break
        }
        panel.setFrameOrigin(at)
    }

    /// Goes, and the music carries on in the main window.
    func close(asked: Bool = false) {
        guard panel != nil else { return }
        let gone = detach()
        showMain(asked: asked)
        fade(gone)
    }

    private func detach() -> NSPanel? {
        guard let panel else { return nil }
        remember()
        panel.attachedSheet.map(panel.endSheet)
        self.panel = nil
        way?.stop()
        way = nil
        goal = nil
        face?.leave()
        face = nil
        panel.delegate = nil
        panel.ignoresMouseEvents = true
        Player.shared.screen?.show(false)
        return panel
    }

    private func fade(_ panel: NSPanel?, to frame: NSRect? = nil) {
        guard let panel else { return }
        guard Motion.isOn, panel.isVisible else { return panel.close() }
        if let frame, let view = panel.contentView { leavingWay = Self.glide(panel, to: frame, in: view) {} }
        Motion.run(frame == nil ? 0.16 : 0.26, { panel.animator().alphaValue = 0 }, then: { [weak self] in
            self?.leavingWay?.stop()
            self?.leavingWay = nil
            panel.close()
        })
    }

    private var leavingWay: Way?

    /// A video that nobody can see does not go on.
    func dismiss() {
        let pauses = isVideo && Player.shared.isPlaying
        close(asked: true)
        if pauses { Player.shared.togglePause() }
    }

    /// Back to Now Playing in the whole window, where it goes to the place of the cover.
    func giveBack() {
        guard let root = RootViewController.current else { return close(asked: true) }
        let gone = detach(), shape = gone?.frame ?? .zero
        if hidden == nil { hidden = root.view.window }
        root.showPlayer(animated: false)
        showMain(asked: true)
        root.view.layoutSubtreeIfNeeded()
        fade(gone, to: root.playingFrame.map { Self.square($0, like: shape) })
    }

    func toggle(_ what: NowPlayingViewController.Panel) {
        face?.toggle(what)
    }

    /// The picture stays where it is, and what opens is under it, or it moves up to make room near the end of the screen.
    func drawerChanged(by height: CGFloat, then: @escaping () -> Void) {
        guard let panel, height != 0 else { return then() }
        let old = goal ?? panel.frame, room = Self.room(panel)
        var frame = old
        frame.size.height += height
        frame.origin.y -= height
        if height > 0 {
            raised = 0
            let low = max(frame.minY, room.minY)
            raised = low - frame.minY
            frame.origin.y = low
            if frame.maxY > room.maxY { frame.origin.y = max(room.maxY - frame.height, room.minY) }
        } else {
            // Back down to where it was before that.
            frame.origin.y -= min(raised, max(frame.minY - room.minY, 0))
            raised = 0
        }
        move(panel, to: frame, animated: true, then: then)
    }

    private var raised: CGFloat = 0

    private func remember() {
        guard let panel else { return }
        let settings = Settings.shared
        let frame = goal ?? panel.frame
        settings.set("PopOut.X", Int(frame.minX))
        // Without what is open under it, as it opens the next time.
        settings.set("PopOut.Y", Int(frame.minY + (face?.drawerHeight ?? 0) - raised))
        settings.set("PopOut.Width", Int(width))
    }

    // MARK: NSWindowDelegate

    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        width = min(max(size.width / narrowing, usual * 0.85), usual * 1.25)
        return self.size(width)
    }

    func windowWillStartLiveResize(_ notification: Notification) { held() }

    func windowDidEndLiveResize(_ notification: Notification) {
        remember()
        panel?.invalidateShadow()
    }
}

final class PopOutPanel: NSPanel {
    /// The queue and the lyrics can be worked with, which needs the keyboard.
    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49: Player.shared.togglePause()
        case 53: PopOut.shared.giveBack()
        case 123: Player.shared.skip(forward: false)
        case 124: Player.shared.skip(forward: true)
        case 125: Player.shared.nudgeVolume(up: false)
        case 126: Player.shared.nudgeVolume(up: true)
        default: super.keyDown(with: event)
        }
    }
}

/// What the small player shows: the cover or the video, its controls over that, and a drawer under it.
final class PopOutFace: NSView {
    private let player = Player.shared
    private let stage = NSView()
    private let cover = CoverView()
    private let video = VideoView()
    private let subtitles = SubtitleView()
    private let shade = GradientView()
    private let dark = FillView()
    private let over = NSView()
    private let title = label("", 13, .semibold, .white)
    private let artist = label("", 12, .regular, .white.withAlphaComponent(0.8))
    private let words: NSStackView
    private let seek = SeekBar()
    private let times = Times()
    private let buttons = stack(.horizontal, 8, [])
    private var line: NSStackView!
    private let corner = stack(.horizontal, 2, [])
    private let drawer = FillView()
    private var lyrics: IconButton!, queue: IconButton!, shuffle: IconButton!, repeats: IconButton!, next: IconButton!
    private var side: [NSView] = []
    private var shape: [NSLayoutConstraint] = []
    /// The picture has all but the drawer, and keeps its height while that comes and goes.
    private var stageEnd: NSLayoutConstraint!
    private var stageHeight: NSLayoutConstraint!
    private var turn = 0
    private(set) var open: NowPlayingViewController.Panel?
    private var content: NSViewController?
    private var isPointed = false
    private var follow: Set<AnyCancellable> = []
    private static let usualDrawer: CGFloat = 320

    var drawerHeight: CGFloat { open == nil ? 0 : Self.usualDrawer }

    init() {
        words = stack(.vertical, 1, [title, artist])
        super.init(frame: .zero)
        cover.pictureSize = .large
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = .black
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        let help = { (key: String) in "\(Settings.shared.int(key)) seconds" }
        let hold = { (sign: Int) in { Player.shared.move(by: sign * Settings.shared.int("Player.Seek.HoldSeconds")) } }
        shuffle = IconButton("shuffle", "Shuffle", side: 30, points: 13) { Player.shared.toggleShuffle() }
        repeats = IconButton("repeat", "Repeat", side: 30, points: 13) { Player.shared.cycleRepeat() }
        next = HoldButton("forward.fill", "Next, or hold to fast-forward", side: 36, points: 18, click: { Player.shared.next() }, hold: hold(1))
        let previous = HoldButton("backward.fill", "Previous, or hold to rewind", side: 36, points: 18, click: { Player.shared.previous() }, hold: hold(-1))
        let back = IconButton(TransportRow.arrow("gobackward", "Player.Seek.BackSeconds"), "Back " + help("Player.Seek.BackSeconds"), side: 34, points: 16) { Player.shared.skip(forward: false) }
        let on = IconButton(TransportRow.arrow("goforward", "Player.Seek.ForwardSeconds"), "Forward " + help("Player.Seek.ForwardSeconds"), side: 34, points: 16) { Player.shared.skip(forward: true) }
        side = [back, previous, next, on]
        for (button, command) in [(shuffle, "shuffle"), (repeats, "repeat"), (next, "next"), (previous, "previous"), (back, "skipBack"), (on, "skipForward")] as [(IconButton?, String)] { button?.command = command }
        for view in [shuffle!, back, previous, PlayButton(side: 54, points: 22), next!, on, repeats!] as [NSView] { buttons.addArrangedSubview(view) }
        buttons.detachesHiddenViews = true
        lyrics = IconButton("quote.bubble", "Lyrics", side: 30, points: 14) { [weak self] in self?.toggle(.lyrics) }
        queue = IconButton("list.bullet", "Queue", side: 30, points: 14) { [weak self] in self?.toggle(.queue) }
        let more = IconButton("ellipsis", "More", side: 30, points: 14) {}
        more.target = self
        more.action = #selector(showMore)
        for view in [lyrics!, queue!, more] { corner.addArrangedSubview(view) }
        let shut = IconButton("xmark", "Close pop-out player", side: 30, points: 13) { PopOut.shared.dismiss() }
        let whole = IconButton("pip.exit", "Return to full window", side: 30, points: 14) { PopOut.shared.giveBack() }
        let left = stack(.horizontal, 2, [shut, whole])
        line = times.line(seek, spacing: 6)

        // It is always over a picture, so everything on it is as in the dark.
        over.appearance = NSAppearance(named: .darkAqua)
        cover.corners = 0
        add(drawer, stage)
        stage.add(cover, video, subtitles, over)
        over.add(shade, dark, words, line, buttons, left, corner)
        for view in [cover, video, over] as [NSView] { view.fill(stage) }
        for view in [shade, dark] as [NSView] { view.fill(over) }
        drawer.isHidden = true
        stageEnd = stage.bottomAnchor.constraint(equalTo: bottomAnchor)
        stageHeight = stage.heightAnchor.constraint(equalToConstant: 0)
        subtitles.bottom = subtitles.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -12)
        activate(stage.topAnchor.constraint(equalTo: topAnchor), stage.leadingAnchor.constraint(equalTo: leadingAnchor), stage.trailingAnchor.constraint(equalTo: trailingAnchor),
                 stageEnd, drawer.topAnchor.constraint(equalTo: stage.bottomAnchor), drawer.leadingAnchor.constraint(equalTo: leadingAnchor), drawer.trailingAnchor.constraint(equalTo: trailingAnchor),
                 drawer.heightAnchor.constraint(equalToConstant: Self.usualDrawer),
                 subtitles.bottom, subtitles.centerXAnchor.constraint(equalTo: stage.centerXAnchor), subtitles.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, multiplier: 0.92),
                 left.topAnchor.constraint(equalTo: over.topAnchor, constant: 8), left.leadingAnchor.constraint(equalTo: over.leadingAnchor, constant: 8),
                 corner.topAnchor.constraint(equalTo: left.topAnchor), corner.trailingAnchor.constraint(equalTo: over.trailingAnchor, constant: -8),
                 buttons.centerXAnchor.constraint(equalTo: over.centerXAnchor), buttons.centerYAnchor.constraint(equalTo: over.centerYAnchor), buttons.heightAnchor.constraint(equalToConstant: 54),
                 line.leadingAnchor.constraint(equalTo: over.leadingAnchor, constant: 14), line.trailingAnchor.constraint(equalTo: over.trailingAnchor, constant: -14), line.bottomAnchor.constraint(equalTo: over.bottomAnchor, constant: -8),
                 words.leadingAnchor.constraint(equalTo: over.leadingAnchor, constant: 16), words.trailingAnchor.constraint(lessThanOrEqualTo: over.trailingAnchor, constant: -16))
        shape = [words.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -4), words.bottomAnchor.constraint(equalTo: over.bottomAnchor, constant: -14)]
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        bind()
        dress()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func bind() {
        player.$now.receive(on: RunLoop.main).sink { [weak self] now in if let now { self?.show(now) } }.store(in: &follow)
        player.$subtitles.receive(on: RunLoop.main).sink { [weak self] in self?.subtitles.show($0) }.store(in: &follow)
        player.$queueVersion.receive(on: RunLoop.main).sink { [weak self] _ in self?.showQueue() }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.tint() }.store(in: &follow)
        player.$isPlaying.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.showControls() }.store(in: &follow)
    }

    private var shown: String?

    private func show(_ now: NowPlaying) {
        if let shown, shown != now.path { [title, artist].forEach { Motion.crossfade($0, seconds: 0.25) } }
        shown = now.path
        title.stringValue = now.title
        artist.stringValue = now.artist
        artist.isHidden = now.artist.isEmpty
        cover.symbol = now.isVideo ? "film" : "music.note"
        cover.show(now.path)
        cover.isHidden = now.isVideo
        video.isHidden = !now.isVideo
        subtitles.isHidden = !now.isVideo
        if now.isVideo, open == .lyrics { toggle(.lyrics) }
        player.screen?.show(now.isVideo)
        dress()
    }

    /// As the settings have it.
    func dress() {
        let settings = Settings.shared
        let wants = { (name: String) in settings.bool("PopOut." + name) }
        side.forEach { $0.isHidden = !wants("SkipButtons") }
        shuffle.isHidden = !wants("Shuffle")
        repeats.isHidden = !wants("Repeat")
        lyrics.isHidden = !wants("Lyrics") || player.now?.isVideo == true
        queue.isHidden = !wants("Queue")
        line.isHidden = !wants("SeekBar")
        shape[0].isActive = false
        shape[1].isActive = false
        shape[wants("SeekBar") ? 0 : 1].isActive = true
        let level: CGFloat = settings.string("PopOut.Shade") == "Light" ? 0.6 : 1
        shade.colours = [.black.withAlphaComponent(0.6 * level), .black.withAlphaComponent(0.3 * level), .black.withAlphaComponent(0.8 * level)]
        dark.colour = settings.string("PopOut.Shade") == "Dark" ? .black.withAlphaComponent(0.4) : nil
        fit()
        tint()
        showQueue()
        showControls()
    }

    private func showQueue() {
        let queue = player.queue
        shuffle.isOn = queue.isShuffling
        shuffle.hint = queue.isShuffling ? "Turn off shuffle" : "Shuffle"
        repeats.isOn = queue.repeats != .off
        repeats.set(queue.repeats == .one ? "repeat.1" : "repeat", ["Repeat off", "Repeat all", "Repeat one"][Int(queue.repeats.rawValue)])
        repeats.hint = PlaybackMenus.repeatHint
        next.isEnabled = player.hasNext
        self.queue.isOn = open == .queue
        lyrics.isOn = open == .lyrics
        self.queue.hint = open == .queue ? "Hide queue" : "Show queue"
        lyrics.hint = open == .lyrics ? "Hide lyrics" : "Show lyrics"
    }

    private func tint() { drawer.colour = Theme.page(player.accent, dark: Theme.isDark(self), setting: "Look.PopOutTint") ?? .windowBackgroundColor }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint() }

    override func layout() {
        super.layout()
        subtitles.fit(stage.bounds.height)
        fit()
    }

    /// What there is room for. The skips go before the shuffle and repeat do, as those tell of something.
    private func fit() {
        let settings = Settings.shared, size = stage.bounds.size
        guard size.width > 0 else { return }
        func set(_ view: NSView, _ isHidden: Bool) { if view.isHidden != isHidden { view.isHidden = isHidden } }
        set(words, !settings.bool("PopOut.TrackText") || size.height < 190)
        let skips = settings.bool("PopOut.SkipButtons")
        var free = size.width - 24 - 54 - (skips ? 2 * 44 : 0)
        for (view, wanted) in [(shuffle!, settings.bool("PopOut.Shuffle")), (repeats!, settings.bool("PopOut.Repeat"))] as [(NSView, Bool)] {
            let fits = wanted && free >= 38
            if fits { free -= 38 }
            set(view, !fits)
        }
        for view in [side[0], side[3]] { set(view, !skips || free < 84) }
    }

    @objc private func showMore(_ sender: NSView) {
        guard let event = NSApp.currentEvent, let menu = menu(for: event) else { return }
        menu.drop(from: sender)
    }

    // MARK: Controls that hide

    var showsControls: Bool { isPointed || Settings.shared.bool("PopOut.KeepControls") || (!player.isPlaying && Settings.shared.bool("Player.Controls.ShowWhenPaused")) }

    private func showControls() {
        let shown = showsControls
        subtitles.lift(shown ? 70 : 0)
        // There is no room for them between the buttons of a small one.
        let words: CGFloat = shown && stage.bounds.height < 320 ? 0 : 1
        if subtitles.alphaValue != words { Motion.run(0.18, { subtitles.animator().alphaValue = words }) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isOn ? 0.2 : 0
            over.animator().alphaValue = shown ? 1 : 0
        }
    }

    override func mouseEntered(with event: NSEvent) { isPointed = true; showControls() }
    override func mouseExited(with event: NSEvent) { isPointed = false; showControls() }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount < 2 else { return PopOut.shared.giveBack() }
        PopOut.shared.held()
        window?.performDrag(with: event)
        // It hears nothing of the pointer while it is dragged.
        lookForPointer()
    }

    private func lookForPointer() {
        guard let window else { return }
        let isIn = window.frame.contains(NSEvent.mouseLocation)
        if isIn != isPointed { isPointed = isIn; showControls() }
    }

    override func scrollWheel(with event: NSEvent) { Wheel.turned(event) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let settings = Settings.shared
        let choices = { (title: String, key: String, all: [(String, String)]) in submenu(title, nil, all.map { name, value in PlaybackMenus.choice(name, key, value) }) }
        return .brief([ActionItem("Return to Full Window", "pip.exit") { PopOut.shared.giveBack() }, .separator(),
                       choices("Size", "PopOut.Size", [("Small", "Small"), ("Medium", "Medium"), ("Large", "Large")]),
                       ActionItem("Always on Top", on: settings.bool("PopOut.OnTop")) { settings.set("PopOut.OnTop", !settings.bool("PopOut.OnTop")) },
                       ActionItem("Keep Controls Visible", on: settings.bool("PopOut.KeepControls")) { settings.set("PopOut.KeepControls", !settings.bool("PopOut.KeepControls")) },
                       .separator()] + (open == .lyrics ? [PlaybackMenus.lyrics(shows: false), .separator()] : []) + [ActionItem("Close Pop-Out Player", "xmark") { PopOut.shared.dismiss() }])
    }

    // MARK: The drawer

    func toggle(_ panel: NowPlayingViewController.Panel) {
        guard [.queue, .lyrics].contains(panel), panel.applies else { return }
        let before = drawerHeight, old = content
        turn += 1
        let turn = turn
        open = open == panel ? nil : panel
        if let open {
            let made: NSViewController = open == .queue ? QueuePanel(isCompact: true) { [weak self] in self?.toggle(.queue) } : LyricsPanel(isCompact: true) { [weak self] in self?.toggle(.lyrics) }
            content = made
            old?.view.removeFromSuperview()
            drawer.isHidden = false
            drawer.add(made.view)
            activate(made.view.topAnchor.constraint(equalTo: drawer.topAnchor, constant: 10), made.view.bottomAnchor.constraint(equalTo: drawer.bottomAnchor),
                     made.view.leadingAnchor.constraint(equalTo: drawer.leadingAnchor), made.view.trailingAnchor.constraint(equalTo: drawer.trailingAnchor))
            layoutSubtreeIfNeeded()
            Motion.slideIn(made.view, by: CGVector(dx: old == nil ? 0 : 18, dy: 0))
        }
        showQueue()
        // The window grows or shrinks under a picture that stays as high as it is.
        if before != drawerHeight, !stageHeight.isActive {
            stageHeight.constant = stage.bounds.height
            stageEnd.isActive = false
            stageHeight.isActive = true
        }
        PopOut.shared.drawerChanged(by: drawerHeight - before) { [weak self] in if self?.turn == turn { self?.settle() } }
    }

    /// As it is once nothing moves.
    func settle() {
        stageHeight.isActive = false
        stageEnd.constant = -drawerHeight
        stageEnd.isActive = true
        if open == nil {
            content?.view.removeFromSuperview()
            content = nil
            drawer.isHidden = true
        }
        lookForPointer()
    }

    func leave() {
        follow = []
        content?.view.removeFromSuperview()
        content = nil
    }
}
