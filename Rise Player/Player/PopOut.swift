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
            guard let self, let key = note.object as? String, key.hasPrefix("PopOut.") || key == "Look.PopOutTint" else { return }
            // The size that is chosen counts for more than the one it was dragged to before.
            if key == "PopOut.Size", Settings.shared.int("PopOut.Width") > 0 { Settings.shared.set("PopOut.Width", Int(usual)) }
            guard let panel else { return }
            switch key {
            case "PopOut.OnTop": panel.level = level
            case "PopOut.Size": narrow = nil; width = usual; fit()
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
    private var usual: CGFloat { ["Small": 220, "Large": 460][Settings.shared.string("PopOut.Size")] ?? 360 }
    private var level: NSWindow.Level { Settings.shared.bool("PopOut.OnTop") ? .floating : .normal }
    private var isVideo: Bool { Player.shared.now?.isVideo ?? false }
    /// How wide what it shows is for its height.
    private var aspect: CGFloat { isVideo && video.width > 0 && video.height > 0 ? min(max(video.width / video.height, 0.4), 3) : isVideo ? 16 / 9 : 1 }
    /// A tall video is narrower, or it would take the whole height of the screen.
    private var narrowing: CGFloat { min(1, aspect).squareRoot() }

    /// How narrow it gets. The queue and the lyrics need some room, and a flat video has to stay high enough for a button.
    private var least: CGFloat { max(144, 96 * aspect, drawer == nil ? 0 : Self.leastOpen) }
    private static let leastOpen: CGFloat = 330, most: CGFloat = 900
    /// How wide it was before something opened under it that needed more.
    private var narrow: CGFloat?

    private func size(_ width: CGFloat) -> NSSize {
        let across = min(max(width * narrowing, least), Self.most).rounded()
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
    func fit(animated: Bool = true, then: @escaping () -> Void = {}) {
        guard let panel, !panel.inLiveResize else { return then() }
        let size = size(width), old = goal ?? panel.frame, room = Self.room(panel)
        guard size != old.size else { return then() }
        // What was coming or going under the picture is done with then, or that would keep its old height.
        face?.settle()
        var frame = NSRect(origin: NSPoint(x: old.minX, y: old.maxY - size.height), size: size)
        if old.midX > room.midX { frame.origin.x = old.maxX - size.width }
        if old.midY < room.midY { frame.origin.y = old.minY }
        frame.origin.x = min(max(frame.minX, room.minX), max(room.maxX - frame.width, room.minX))
        frame.origin.y = min(max(frame.minY, room.minY), max(room.maxY - frame.height, room.minY))
        move(panel, to: frame, animated: animated, then: then)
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
        narrow = nil
        // The size it was left at.
        let last = CGFloat(settings.int("PopOut.Width"))
        if last > 0 { width = last }

        let panel = PopOutPanel(contentRect: NSRect(origin: .zero, size: size(width)), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        let face = PopOutFace()
        self.panel = panel
        self.face = face
        panel.title = "Pop-Out Player"
        panel.isReleasedWhenClosed = false
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .black
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = face
        panel.toolbar = face.bar.toolbar
        panel.toolbarStyle = .unifiedCompact
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.standardWindowButton(.closeButton)?.toolTip = "Close pop-out player"
        // The toolbar makes a window higher.
        panel.setFrame(NSRect(origin: .zero, size: size(width)), display: false)
        panel.delegate = self
        Player.shared.screen?.show(isVideo)
        place(cover)
        Extensions.shared.ask("lyrics.refresh")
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
        guard let face, let panel else { return }
        guard face.open == nil, what.applies, (goal ?? panel.frame).width < Self.leastOpen else { return face.toggle(what) }
        let before = width
        width = Self.leastOpen / narrowing
        fit { [weak self] in
            guard let self, self.face === face, face.open == nil else { return }
            face.toggle(what)
            narrow = before
        }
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
        move(panel, to: frame, animated: true) { [weak self] in
            then()
            guard let self, height < 0, drawer == nil, let narrow else { return }
            self.narrow = nil
            width = narrow
            fit()
        }
    }

    private var raised: CGFloat = 0

    private func remember() {
        guard let panel else { return }
        let settings = Settings.shared
        let frame = goal ?? panel.frame
        settings.set("PopOut.X", Int(frame.minX))
        // Without what is open under it, as it opens the next time.
        settings.set("PopOut.Y", Int(frame.minY + (face?.drawerHeight ?? 0) - raised))
        settings.set("PopOut.Width", Int(narrow ?? width))
    }

    // MARK: NSWindowDelegate

    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        // The lower edge changes only the height.
        let across = size.width != sender.frame.width ? size.width : (size.height - (face?.drawerHeight ?? 0)) * aspect
        width = min(max(across, least), Self.most) / narrowing
        narrow = nil
        return self.size(width)
    }

    func windowWillStartLiveResize(_ notification: Notification) { held() }
    /// The titlebar moves it too.
    func windowWillMove(_ notification: Notification) { held() }
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss()
        return false
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        remember()
        panel?.invalidateShadow()
    }
}

final class PopOutPanel: NSPanel {
    /// The queue and the lyrics can be worked with, which needs the keyboard.
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }

    /// The titlebar with all that is on it, which comes and goes with the other controls.
    var top: NSView? { standardWindowButton(.closeButton)?.superview?.superview }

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

/// What the small player has in its toolbar: back to the whole window at the left, and what can be opened at the right.
@MainActor
final class PopOutBar: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "PopOut")
    private let back = ToolItem("Return to Full Window", "pip.exit", help: "Return to full window") { PopOut.shared.giveBack() }
    private let lyrics = ToolItem("Lyrics", "quote.bubble") { PopOut.shared.toggle(.lyrics) }
    private let queue = ToolItem("Queue", "list.bullet") { PopOut.shared.toggle(.queue) }
    private let more: ToolMenu
    private var items: [NSToolbarItem] { [back, lyrics, queue, more] }

    init(more items: @escaping () -> [NSMenuItem]) {
        more = ToolMenu("More", "ellipsis", items)
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        // The system draws them faintly while another app is in front, which is most of the time here, unless they have a colour.
        for item in self.items { item.image = item.image?.withSymbolConfiguration(.init(paletteColors: [.white])) }
    }

    /// What there is no room for is in the menu.
    func fit(_ width: CGFloat, lyrics wantsLyrics: Bool, queue wantsQueue: Bool) {
        func set(_ item: NSToolbarItem, _ isHidden: Bool) { if item.isHidden != isHidden { item.isHidden = isHidden } }
        set(back, width < 170)
        set(lyrics, !wantsLyrics || width < 250)
        set(queue, !wantsQueue || width < 250)
    }

    func show(_ open: NowPlayingViewController.Panel?) {
        for (item, panel, name) in [(lyrics, .lyrics, "lyrics"), (queue, .queue, "queue")] as [(ToolItem, NowPlayingViewController.Panel, String)] {
            item.toolTip = Shortcuts.tip((open == panel ? "Hide " : "Show ") + name, name)
            if #available(macOS 26.0, *) { item.style = open == panel ? .prominent : .plain }
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [back.itemIdentifier, .flexibleSpace, lyrics.itemIdentifier, queue.itemIdentifier, more.itemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        items.first { $0.itemIdentifier == id }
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
    private(set) lazy var bar = PopOutBar { [weak self] in self?.choices() ?? [] }
    private let drawer = FillView()
    private var play: IconButton!, shuffle: IconButton!, repeats: IconButton!, next: IconButton!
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
        layer?.backgroundColor = .black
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
        play = IconButton("play.fill", "Play", side: 56, points: 22) { Player.shared.togglePause() }
        play.command = "playPause"
        for button in [shuffle!, back, previous, play!, next!, on, repeats!] {
            button.overPicture()
            buttons.addArrangedSubview(button)
        }
        buttons.detachesHiddenViews = true
        line = times.line(seek, spacing: 6)

        // It is always over a picture, so everything on it is as in the dark.
        over.appearance = NSAppearance(named: .darkAqua)
        cover.corners = 0
        add(drawer, stage)
        stage.add(cover, video, subtitles, over)
        over.add(shade, dark, words, line, buttons)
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
                 buttons.centerXAnchor.constraint(equalTo: over.centerXAnchor), buttons.centerYAnchor.constraint(equalTo: over.centerYAnchor),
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
        player.$isPlaying.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] isPlaying in
            self?.play.set(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play")
            self?.showControls()
        }.store(in: &follow)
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
        bar.show(open)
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
        let across = size.width, high = size.height, isSmall = min(across, high) < 240, isTiny = min(across, high) < 170
        let main: CGFloat = isTiny ? 40 : isSmall ? 46 : 56, side: CGFloat = isTiny ? 30 : isSmall ? 34 : 38, gap: CGFloat = isSmall ? 6 : 8
        play.resize(main, points: isTiny ? 15 : isSmall ? 18 : 22)
        for button in [shuffle!, repeats!] + self.side.compactMap({ $0 as? IconButton }) { button.resize(side, points: isTiny ? 11 : isSmall ? 13 : 15) }
        buttons.spacing = gap

        let hasLine = settings.bool("PopOut.SeekBar") && high >= 150 && across >= 170
        set(line, !hasLine)
        if !shape[hasLine ? 0 : 1].isActive {
            shape[hasLine ? 1 : 0].isActive = false
            shape[hasLine ? 0 : 1].isActive = true
        }
        let hasTimes = settings.bool("Player.TimeOnSeekBar") && across >= 260
        set(times.elapsed, !hasTimes)
        set(times.total, !hasTimes)
        set(words, !settings.bool("PopOut.TrackText") || high < 200)
        bar.fit(across, lyrics: settings.bool("PopOut.Lyrics") && player.now?.isVideo != true && Extensions.shared.has(.lyrics), queue: settings.bool("PopOut.Queue"))

        var free = across - 20 - main
        /// Two at a time, or one.
        func take(_ many: CGFloat, _ wanted: Bool) -> Bool {
            guard wanted, free >= many * (side + gap) else { return false }
            free -= many * (side + gap)
            return true
        }
        let skips = take(2, settings.bool("PopOut.SkipButtons"))
        for view in [self.side[1], self.side[2]] { set(view, !skips) }
        set(shuffle, !take(1, settings.bool("PopOut.Shuffle")))
        set(repeats, !take(1, settings.bool("PopOut.Repeat")))
        let jumps = take(2, skips)
        for view in [self.side[0], self.side[3]] { set(view, !jumps) }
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
            (window as? PopOutPanel)?.top?.animator().alphaValue = shown ? 1 : 0
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // It lies over the picture too.
        (window as? PopOutPanel)?.top?.appearance = over.appearance
        showControls()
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

    override func menu(for event: NSEvent) -> NSMenu? { .brief(choices()) }

    /// Also what a small one has no room for.
    private func choices() -> [NSMenuItem] {
        let settings = Settings.shared
        let choices = { (title: String, key: String, all: [(String, String)]) in submenu(title, nil, all.map { name, value in PlaybackMenus.choice(name, key, value) }) }
        let panels = [(.queue, "Queue", "list.bullet"), (.lyrics, "Lyrics", "quote.bubble")] as [(NowPlayingViewController.Panel, String, String)]
        // The same as in the window, without what this menu has itself.
        let all = PlaybackMenus.short(), song = all.items.filter { $0.title != "Lyrics" }
        all.removeAllItems()
        let hidden: [NSMenuItem] = side[1].isHidden ? [ActionItem("Next", "forward.fill") { Player.shared.next() }.enabled(player.hasNext), ActionItem("Previous", "backward.fill") { Player.shared.previous() }, .separator()] : []
        return hidden + panels.filter(\.0.applies).map { panel, name, picture in ActionItem(name, picture, on: open == panel) { PopOut.shared.toggle(panel) } } + [
                       .separator(), ActionItem("Return to Full Window", "pip.exit") { PopOut.shared.giveBack() }, .separator(),
                       choices("Size", "PopOut.Size", [("Small", "Small"), ("Medium", "Medium"), ("Large", "Large")]),
                       ActionItem("Always on Top", on: settings.bool("PopOut.OnTop")) { settings.set("PopOut.OnTop", !settings.bool("PopOut.OnTop")) },
                       ActionItem("Keep Controls Visible", on: settings.bool("PopOut.KeepControls")) { settings.set("PopOut.KeepControls", !settings.bool("PopOut.KeepControls")) },
                       .separator()] + song + [.separator()] + (open == .lyrics ? PlaybackMenus.lyrics(shows: false) + [.separator()] : []) + [ActionItem("Close Pop-Out Player", "xmark") { PopOut.shared.dismiss() }]
    }

    // MARK: The drawer

    func toggle(_ panel: NowPlayingViewController.Panel) {
        guard [.queue, .lyrics].contains(panel), panel.applies else { return }
        let before = drawerHeight, old = content
        turn += 1
        let turn = turn
        open = open == panel ? nil : panel
        if let open {
            let made: NSViewController = open == .queue ? QueuePanel(isCompact: true) { [weak self] in self?.toggle(.queue) } : Extensions.shared.lyrics(isCompact: true) { [weak self] in self?.toggle(.lyrics) }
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
