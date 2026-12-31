import AppKit
import Combine

/// The small player that stays over other windows, on every space.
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
            now == nil ? close() : fit()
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

    /// Keeps the corner it is nearest to where it is.
    func fit(animated: Bool = false) {
        guard let panel else { return }
        let size = size(width), old = panel.frame, room = (panel.screen ?? .main)?.visibleFrame ?? old
        var frame = NSRect(origin: NSPoint(x: old.minX, y: old.maxY - size.height), size: size)
        if old.midX > room.midX { frame.origin.x = old.maxX - size.width }
        if old.midY < room.midY { frame.origin.y = old.minY }
        frame.origin.x = min(max(frame.minX, room.minX), max(room.maxX - frame.width, room.minX))
        frame.origin.y = min(max(frame.minY, room.minY), max(room.maxY - frame.height, room.minY))
        panel.setFrame(frame, display: true, animate: animated && Motion.isOn && panel.isVisible)
    }

    // MARK: Coming and going

    func open(quietly: Bool = false) {
        guard panel == nil, Player.shared.now != nil else { return }
        let settings = Settings.shared, root = RootViewController.current
        let cover = root?.playingFrame
        if root?.view.window?.styleMask.contains(.fullScreen) == true { root?.view.window?.toggleFullScreen(nil) }
        root?.hidePlayer()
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
        if !quietly { panel.orderFrontRegardless() }
        SongLyrics.shared.objectWillChange.send()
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

    /// Goes, and the music carries on. A video that nobody can see does not.
    func close() {
        guard let panel else { return }
        remember()
        self.panel = nil
        face?.leave()
        face = nil
        panel.delegate = nil
        panel.close()
        Player.shared.screen?.show(false)
    }

    func dismiss() {
        close()
        if isVideo, Player.shared.isPlaying { Player.shared.togglePause() }
    }

    /// Back to the whole window.
    func giveBack() {
        close()
        guard let root = RootViewController.current else { return }
        root.showPlayer()
        root.view.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func toggle(_ what: NowPlayingViewController.Panel) {
        face?.toggle(what)
    }

    /// The face stays where it is, and what opens is under it, or over it near the end of the screen.
    func drawerChanged(by height: CGFloat) {
        guard let panel, height != 0 else { return }
        let room = (panel.screen ?? .main)?.visibleFrame ?? .infinite
        var frame = panel.frame
        frame.size.height += height
        frame.origin.y -= height
        frame.origin.y = max(frame.minY, room.minY)
        if frame.maxY > room.maxY { frame.origin.y = max(room.maxY - frame.height, room.minY) }
        panel.setFrame(frame, display: true, animate: Motion.isOn && panel.isVisible)
    }

    private func remember() {
        guard let panel else { return }
        let settings = Settings.shared
        settings.set("PopOut.X", Int(panel.frame.minX))
        settings.set("PopOut.Y", Int(panel.frame.minY))
        settings.set("PopOut.Width", Int(width))
    }

    // MARK: NSWindowDelegate

    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        width = min(max(size.width / narrowing, usual * 0.85), usual * 1.25)
        return self.size(width)
    }

    func windowDidEndLiveResize(_ notification: Notification) { remember() }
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
    private let topShade = GradientView()
    private let over = NSView()
    private let title = label("", 13, .semibold, .white)
    private let artist = label("", 12, .regular, .white.withAlphaComponent(0.8))
    private let words: NSStackView
    private let seek = SeekBar()
    private let buttons = stack(.horizontal, 2, [])
    private let corner = stack(.horizontal, 2, [])
    private let drawer = FillView()
    private var lyrics: IconButton!, queue: IconButton!, shuffle: IconButton!, repeats: IconButton!, next: IconButton!
    private var side: [NSView] = []
    private var shape: [NSLayoutConstraint] = []
    private var drawerSize: NSLayoutConstraint!
    private(set) var open: NowPlayingViewController.Panel?
    private var content: NSViewController?
    private var isPointed = false
    private var follow: Set<AnyCancellable> = []
    private static let usualDrawer: CGFloat = 320

    var drawerHeight: CGFloat { open == nil ? 0 : Self.usualDrawer }

    init() {
        words = stack(.vertical, 1, [title, artist])
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        let help = { (key: String) in "\(Settings.shared.int(key)) seconds" }
        let hold = { (sign: Int) in { Player.shared.move(by: sign * Settings.shared.int("Player.Seek.HoldSeconds")) } }
        shuffle = IconButton("shuffle", "Shuffle", side: 28, points: 12) { Player.shared.toggleShuffle() }
        repeats = IconButton("repeat", "Repeat", side: 28, points: 12) { Player.shared.cycleRepeat() }
        next = HoldButton("forward.fill", "Next (hold to fast-forward)", side: 30, points: 14, click: { Player.shared.next() }, hold: hold(1))
        let previous = HoldButton("backward.fill", "Previous (hold to rewind)", side: 30, points: 14, click: { Player.shared.previous() }, hold: hold(-1))
        let back = IconButton("gobackward", "Back " + help("Player.Seek.BackSeconds"), side: 30, points: 14) { Player.shared.skip(forward: false) }
        let on = IconButton("goforward", "Forward " + help("Player.Seek.ForwardSeconds"), side: 30, points: 14) { Player.shared.skip(forward: true) }
        side = [back, previous, next, on]
        for view in [shuffle!, back, previous, PlayButton(side: 38, points: 15), next!, on, repeats!] as [NSView] { buttons.addArrangedSubview(view) }
        lyrics = IconButton("quote.bubble", "Lyrics", side: 28, points: 13) { [weak self] in self?.toggle(.lyrics) }
        queue = IconButton("list.bullet", "Queue", side: 28, points: 13) { [weak self] in self?.toggle(.queue) }
        for view in [lyrics!, queue!] { corner.addArrangedSubview(view) }
        let shut = IconButton("xmark", "Close", side: 28, points: 12) { PopOut.shared.dismiss() }
        let whole = IconButton("pip.exit", "Return to full window", side: 28, points: 13) { PopOut.shared.giveBack() }
        let left = stack(.horizontal, 2, [shut, whole])

        // It is always over a picture, so everything on it is as in the dark.
        over.appearance = NSAppearance(named: .darkAqua)
        cover.corners = 0
        seek.setContentHuggingPriority(.init(1), for: .horizontal)
        add(stage, drawer)
        stage.add(cover, video, subtitles, over)
        over.add(topShade, shade, words, seek, buttons, left, corner)
        for view in [cover, video, over] as [NSView] { view.fill(stage) }
        drawerSize = drawer.heightAnchor.constraint(equalToConstant: 0)
        subtitles.bottom = subtitles.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -12)
        activate(stage.topAnchor.constraint(equalTo: topAnchor), stage.leadingAnchor.constraint(equalTo: leadingAnchor), stage.trailingAnchor.constraint(equalTo: trailingAnchor),
                 stage.bottomAnchor.constraint(equalTo: drawer.topAnchor), drawer.leadingAnchor.constraint(equalTo: leadingAnchor), drawer.trailingAnchor.constraint(equalTo: trailingAnchor),
                 drawer.bottomAnchor.constraint(equalTo: bottomAnchor), drawerSize,
                 subtitles.bottom, subtitles.centerXAnchor.constraint(equalTo: stage.centerXAnchor), subtitles.widthAnchor.constraint(lessThanOrEqualTo: stage.widthAnchor, multiplier: 0.92),
                 topShade.topAnchor.constraint(equalTo: over.topAnchor), topShade.leadingAnchor.constraint(equalTo: over.leadingAnchor), topShade.trailingAnchor.constraint(equalTo: over.trailingAnchor), topShade.heightAnchor.constraint(equalToConstant: 60),
                 shade.bottomAnchor.constraint(equalTo: over.bottomAnchor), shade.leadingAnchor.constraint(equalTo: over.leadingAnchor), shade.trailingAnchor.constraint(equalTo: over.trailingAnchor), shade.heightAnchor.constraint(equalTo: over.heightAnchor, multiplier: 0.75),
                 left.topAnchor.constraint(equalTo: over.topAnchor, constant: 8), left.leadingAnchor.constraint(equalTo: over.leadingAnchor, constant: 8),
                 corner.topAnchor.constraint(equalTo: left.topAnchor), corner.trailingAnchor.constraint(equalTo: over.trailingAnchor, constant: -8),
                 buttons.centerXAnchor.constraint(equalTo: over.centerXAnchor), buttons.bottomAnchor.constraint(equalTo: over.bottomAnchor, constant: -8), buttons.heightAnchor.constraint(equalToConstant: 38),
                 seek.leadingAnchor.constraint(equalTo: over.leadingAnchor, constant: 8), seek.trailingAnchor.constraint(equalTo: over.trailingAnchor, constant: -8), seek.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -2),
                 words.leadingAnchor.constraint(equalTo: over.leadingAnchor, constant: 15), words.trailingAnchor.constraint(lessThanOrEqualTo: over.trailingAnchor, constant: -15))
        shape = [words.bottomAnchor.constraint(equalTo: seek.topAnchor, constant: -2), words.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -6)]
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

    private func show(_ now: NowPlaying) {
        title.stringValue = now.title
        artist.stringValue = now.artist
        artist.isHidden = now.artist.isEmpty
        cover.symbol = now.isVideo ? "film" : "music.note"
        cover.show(now.path, large: true)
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
        // All of them do not fit on the smallest.
        if bounds.width > 0, bounds.width < 270 { side.first?.isHidden = true; side.last?.isHidden = true }
        shuffle.isHidden = !wants("Shuffle")
        repeats.isHidden = !wants("Repeat")
        lyrics.isHidden = !wants("Lyrics") || player.now?.isVideo == true
        queue.isHidden = !wants("Queue")
        seek.isHidden = !wants("SeekBar")
        words.isHidden = !wants("TrackText") || stage.bounds.height > 0 && stage.bounds.height < 160
        shape[0].isActive = false
        shape[1].isActive = false
        shape[wants("SeekBar") ? 0 : 1].isActive = true
        let dark: CGFloat = ["Light": 0.5, "Dark": 0.92][settings.string("PopOut.Shade")] ?? 0.75
        shade.colours = [.clear, .black.withAlphaComponent(dark * 0.6), .black.withAlphaComponent(dark)]
        topShade.colours = [.black.withAlphaComponent(dark * 0.7), .clear]
        tint()
        showQueue()
        showControls()
    }

    private func showQueue() {
        let queue = player.queue
        shuffle.isOn = queue.isShuffling
        repeats.isOn = queue.repeats != .off
        repeats.set(queue.repeats == .one ? "repeat.1" : "repeat", ["Repeat off", "Repeat all", "Repeat one"][Int(queue.repeats.rawValue)])
        next.isEnabled = player.hasNext
        self.queue.isOn = open == .queue
        lyrics.isOn = open == .lyrics
    }

    private func tint() { drawer.colour = Theme.page(player.accent, dark: Theme.isDark(self), setting: "Look.PopOutTint") ?? .windowBackgroundColor }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint() }

    override func layout() {
        super.layout()
        subtitles.fit(stage.bounds.height)
        let hidden = !Settings.shared.bool("PopOut.TrackText") || stage.bounds.height < 160
        if words.isHidden != hidden { words.isHidden = hidden }
    }

    // MARK: Controls that hide

    var showsControls: Bool { isPointed || Settings.shared.bool("PopOut.KeepControls") || (!player.isPlaying && Settings.shared.bool("Player.Controls.ShowWhenPaused")) }

    private func showControls() {
        let shown = showsControls
        subtitles.lift(shown ? 100 : 0)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isOn ? 0.2 : 0
            over.animator().alphaValue = shown ? 1 : 0
        }
    }

    override func mouseEntered(with event: NSEvent) { isPointed = true; showControls() }
    override func mouseExited(with event: NSEvent) { isPointed = false; showControls() }

    override func mouseDown(with event: NSEvent) {
        event.clickCount == 2 ? PopOut.shared.giveBack() : window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) { Wheel.turned(event) }

    override func menu(for event: NSEvent) -> NSMenu? {
        let settings = Settings.shared
        let choices = { (title: String, key: String, all: [(String, String)]) in submenu(title, nil, all.map { name, value in PlaybackMenus.choice(name, key, value) }) }
        return NSMenu([ActionItem("Return to full window", "pip.exit") { PopOut.shared.giveBack() }, .separator(),
                       choices("Size", "PopOut.Size", [("Small", "Small"), ("Medium", "Medium"), ("Large", "Large")]),
                       ActionItem("Always on Top", on: settings.bool("PopOut.OnTop")) { settings.set("PopOut.OnTop", !settings.bool("PopOut.OnTop")) },
                       ActionItem("Keep Controls Visible", on: settings.bool("PopOut.KeepControls")) { settings.set("PopOut.KeepControls", !settings.bool("PopOut.KeepControls")) },
                       .separator(), ActionItem("Close") { PopOut.shared.dismiss() }])
    }

    // MARK: The drawer

    func toggle(_ panel: NowPlayingViewController.Panel) {
        if panel == .lyrics, player.now?.isVideo == true { return }
        let before = drawerHeight
        content?.view.removeFromSuperview()
        content = nil
        open = open == panel ? nil : panel
        if let open {
            let made: NSViewController = open == .queue ? QueuePanel { [weak self] in self?.toggle(.queue) } : LyricsPanel { [weak self] in self?.toggle(.lyrics) }
            content = made
            drawer.add(made.view)
            activate(made.view.topAnchor.constraint(equalTo: drawer.topAnchor, constant: 10), made.view.bottomAnchor.constraint(equalTo: drawer.bottomAnchor),
                     made.view.leadingAnchor.constraint(equalTo: drawer.leadingAnchor), made.view.trailingAnchor.constraint(equalTo: drawer.trailingAnchor))
        }
        drawerSize.constant = drawerHeight
        showQueue()
        PopOut.shared.drawerChanged(by: drawerHeight - before)
    }

    func leave() {
        follow = []
        content?.view.removeFromSuperview()
        content = nil
    }
}
