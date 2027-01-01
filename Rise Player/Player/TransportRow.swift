import AppKit
import Combine

/// The playback buttons where the listener put them: some at the left, some in the middle and some at the right, with what there
/// is no room for in the menu at the end. The bar over the library has them smaller than the page of what plays.
final class TransportRow: NSView {
    struct Size {
        let side: CGFloat, points: CGFloat, play: CGFloat, playPoints: CGFloat, spacing: CGFloat, gap: CGFloat
        /// Whether the volume has a slider beside it where there is room.
        let hasSlider: Bool

        static let full = Size(side: 34, points: 16, play: 48, playPoints: 19, spacing: 4, gap: 16, hasSlider: true)
        static let mini = Size(side: 30, points: 14, play: 36, playPoints: 15, spacing: 2, gap: 12, hasSlider: false)
    }

    private let metrics: Size
    private let player = Player.shared
    private let groups: [NSStackView]
    private let more: IconButton
    private var chosen = BarLayout.chosen
    /// What is on the bar now, from the left.
    private(set) var shown: [[TransportControl]] = []
    private(set) var dropped: [TransportControl] = []
    private var buttons: [TransportControl: NSView] = [:]
    private var sliderShown = false
    private var follow: Set<AnyCancellable> = []
    /// Which panel is open beside it.
    var panel: NowPlayingViewController.Panel? { didSet { if panel != oldValue { refresh(); needsLayout = true } } }

    private static let keys = ["Player.TransportLayout", "Player.TransportPreset", "Player.TimeOnSeekBar", "Player.ShuffleRepeatInQueue", "Player.Seek.BackSeconds", "Player.Seek.ForwardSeconds"]

    init(_ metrics: Size) {
        self.metrics = metrics
        groups = (0..<3).map { _ in stack(.horizontal, metrics.spacing, []) }
        more = IconButton("ellipsis", "More", side: metrics.side, points: metrics.points) {}
        super.init(frame: .zero)
        add(groups[0], groups[1], groups[2], more)
        more.target = self
        more.action = #selector(showMore)
        activate(heightAnchor.constraint(equalToConstant: metrics.play), groups[1].centerXAnchor.constraint(equalTo: centerXAnchor), groups[0].leadingAnchor.constraint(equalTo: leadingAnchor),
                 groups[2].trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -metrics.spacing), more.trailingAnchor.constraint(equalTo: trailingAnchor), more.centerYAnchor.constraint(equalTo: centerYAnchor))
        for group in groups {
            group.setHuggingPriority(.required, for: .horizontal)
            group.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }

        let changes: [AnyPublisher<Void, Never>] = [
            player.$now.map { _ in () }.eraseToAnyPublisher(), player.$chapters.map { _ in () }.eraseToAnyPublisher(), player.$isBusy.map { _ in () }.eraseToAnyPublisher(),
            // Hours need more room than minutes.
            player.$duration.map { $0 >= 3_600_000 }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .settingChanged).filter { Self.keys.contains($0.object as? String ?? "") }.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes).receive(on: RunLoop.main).sink { [weak self] in self?.rebuild() }.store(in: &follow)
        player.$queueVersion.map { _ in () }.merge(with: player.$isMuted.map { _ in () }, player.$volume.map { _ in () }, player.$castsTo.map { _ in () }).receive(on: RunLoop.main).sink { [weak self] in self?.refresh() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &follow)
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func rebuild() {
        chosen = .chosen
        shown = []
        buttons = [:]
        needsLayout = true
    }

    override func layout() {
        arrange()
        super.layout()
    }

    // MARK: Fitting

    private func width(_ control: TransportControl) -> CGFloat {
        switch control {
        case .play: metrics.play
        case .time: player.duration >= 3_600_000 ? 134 : 100
        case .quality: 54
        default: metrics.side
        }
    }

    /// Those that tell of something open now, and are there to close it again.
    private func isPinned(_ control: TransportControl) -> Bool {
        switch control {
        case .queue: panel == .queue
        case .lyrics: panel == .lyrics
        case .settings: panel == .settings
        case .fullScreen: isFullScreen
        case .volume: player.castsTo != nil
        default: false
        }
    }

    private var isFullScreen: Bool { window?.styleMask.contains(.fullScreen) ?? false }

    /// Puts as many of them on the bar as there is room for.
    private func arrange() {
        guard bounds.width > 0 else { return }
        var wanted = [chosen.left, chosen.center, chosen.right].map(chosen.controls)
        var inMenu = chosen.controls(chosen.overflow)
        let pinned = inMenu.filter(isPinned)
        wanted[2] += pinned
        inMenu.removeAll(where: pinned.contains)
        func needed(_ slider: Bool) -> CGFloat {
            var widths = wanted.map { group in group.reduce(0) { $0 + width($1) + metrics.spacing } + (slider && group.contains(.volume) ? 86 + metrics.spacing : 0) }
            widths[2] += metrics.side
            // Only with something in the middle do both sides need the same.
            return widths[1] == 0 ? widths[0] + widths[2] + metrics.gap : widths[1] + 2 * max(widths[0], widths[2]) + 2 * metrics.gap
        }
        let slider = metrics.hasSlider && needed(true) <= bounds.width
        var gone: [TransportControl] = []
        for control in TransportControl.spare where needed(slider) > bounds.width && !isPinned(control) {
            guard let group = wanted.firstIndex(where: { $0.contains(control) }) else { continue }
            wanted[group].removeAll { $0 == control }
            gone.append(control)
        }
        dropped = gone.reversed() + inMenu
        guard wanted != shown || slider != sliderShown else { return }
        (shown, sliderShown) = (wanted, slider)
        for (group, controls) in zip(groups, wanted) {
            group.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for control in controls {
                let view = buttons[control] ?? make(control)
                (view as? IconButton)?.command = Commands.all[control.command] == nil || control == .settings || control == .volume ? nil : control.command
                buttons[control] = view
                group.addArrangedSubview(view)
                if control == .volume, slider {
                    let volume = VolumeSlider()
                    volume.size(86, nil)
                    group.addArrangedSubview(volume)
                }
            }
        }
        refresh()
    }

    // MARK: The buttons

    /// The numbers Apple has drawn an arrow for.
    static func arrow(_ name: String, _ key: String) -> String {
        let seconds = Settings.shared.int(key)
        return [5, 10, 15, 30, 45, 60, 75, 90].contains(seconds) ? "\(name).\(seconds)" : name
    }

    private func icon(_ name: String, _ help: String, _ action: @escaping () -> Void) -> IconButton { IconButton(name, help, side: metrics.side, points: metrics.points, action: action) }

    /// One that jumps through the song while it is held.
    private func holding(_ name: String, _ help: String, forward: Bool, _ click: @escaping () -> Void) -> HoldButton {
        HoldButton(name, help, side: metrics.side, points: metrics.points, click: click, hold: { Player.shared.move(by: (forward ? 1 : -1) * Settings.shared.int("Player.Seek.HoldSeconds")) })
    }

    private func make(_ control: TransportControl) -> NSView {
        let seconds = { (key: String) in "\(Settings.shared.int(key)) seconds" }
        let menu = { [weak self] (name: String, help: String, items: @escaping () -> [NSMenuItem]) -> IconButton in
            guard let self else { return IconButton(name, help) {} }
            return icon(name, help) { [weak self] in if let view = self?.buttons[control] { NSMenu.brief(items()).drop(from: view, above: true) } }
        }
        switch control {
        case .play: return PlayButton(side: metrics.play, points: metrics.playPoints)
        case .skipBack: return holding(Self.arrow("gobackward", "Player.Seek.BackSeconds"), "Back " + seconds("Player.Seek.BackSeconds"), forward: false) { Player.shared.skip(forward: false) }
        case .skipForward: return holding(Self.arrow("goforward", "Player.Seek.ForwardSeconds"), "Forward " + seconds("Player.Seek.ForwardSeconds"), forward: true) { Player.shared.skip(forward: true) }
        case .previous:
            let button = holding("backward.fill", "Previous, or hold to rewind", forward: false) { Player.shared.previous() }
            button.middle = { Player.shared.stepChapter(forward: false) }
            return button
        case .next:
            let button = holding("forward.fill", "Next, or hold to fast-forward", forward: true) { Player.shared.next() }
            button.middle = { Player.shared.stepChapter(forward: true) }
            return button
        case .time: return TimeButton(width(.time), metrics.side)
        case .chapters: return menu("list.bullet.rectangle", "Chapters") { PlaybackMenus.chapters().submenu.map(Self.taken) ?? [] }
        case .quality:
            let button = WordButton("Quality") {}
            button.size(width(.quality), metrics.side)
            button.pressing = { [weak button] in if let button { NSMenu(PlaybackMenus.quality()?.submenu.map(Self.taken) ?? []).drop(from: button, above: true) } }
            return button
        case .tracks: return menu("captions.bubble", "Subtitles and audio tracks") { (PlaybackMenus.subtitles().submenu.map(Self.taken) ?? []) + [.separator(), PlaybackMenus.audioTracks()] }
        case .speed: return menu("gauge.with.needle", "Playback speed and pitch") { PlaybackMenus.speed().submenu.map(Self.taken) ?? [] }
        case .open: return menu("folder", "Open") { Self.openings() }
        case .customise: return menu("slider.horizontal.3", "Customise Now Playing") { PlaybackMenus.customise().submenu.map(Self.taken) ?? [] }
        case .volume: return VolumeButton(side: metrics.side, points: metrics.points)
        case .share: return icon("square.and.arrow.up", "Share") { [weak self] in Actions.share(from: self?.buttons[.share]) }
        case .lyrics:
            let button = icon("quote.bubble", "Lyrics") { Commands.run("lyrics") }
            button.secondary = { PlaybackMenus.lyricsText().submenu }
            return button
        case .settings: return icon("gearshape", "Settings") { PopOut.shared.isShown ? SettingsWindow.show() : RootViewController.current?.togglePanel(.settings) }
        case .fit:
            let button = icon("arrow.up.left.and.down.right.magnifyingglass", "Zoom to fill") { Commands.run("zoom") }
            button.secondary = { NSMenu((PlaybackMenus.fit().submenu.map(Self.taken) ?? []) + [.separator(), PlaybackMenus.shape()]) }
            return button
        default:
            let command = Commands.all[control.command]
            return icon(command?.symbol ?? "questionmark", command?.title.replacingOccurrences(of: "…", with: "") ?? control.rawValue) { Commands.run(control.command) }
        }
    }

    /// What there is to open, as in the File menu.
    static func openings() -> [NSMenuItem] {
        ["openFiles", "openAddress", "openDisc"].map { PlaybackMenus.command($0) }
    }

    /// The items of a menu, to be shown in another.
    private static func taken(_ menu: NSMenu) -> [NSMenuItem] {
        let items = menu.items
        menu.removeAllItems()
        return items
    }

    /// What is on, and what can be used.
    func refresh() {
        for (control, view) in buttons {
            if control == .quality { (view as? WordButton)?.show(PlaybackMenus.qualityName ?? "Auto", "Quality: ") }
            guard let button = view as? IconButton else { continue }
            switch control {
            case .volume:
                button.set(player.castsTo == nil ? VolumeSlider.symbol(player.volume, player.isMuted) : "tv", player.castsTo.map { "Audio, playing on \($0)" } ?? "Audio and devices")
                button.setAccessibilityValue(player.isMuted ? "Muted" : "\(player.volume)%")
            case .queue: (button.isOn, button.hint) = (panel == .queue, panel == .queue ? "Hide queue" : "Show queue")
            case .lyrics: (button.isOn, button.hint) = (panel == .lyrics, panel == .lyrics ? "Hide lyrics" : "Show lyrics")
            case .settings: (button.isOn, button.hint) = (panel == .settings, panel == .settings ? "Hide settings" : "Show settings")
            case .compactOverlay: button.hint = PopOut.shared.isShown ? "Close pop-out player" : "Open pop-out player"
            case .shuffle:
                button.isOn = player.queue.isShuffling
                button.hint = button.isOn ? "Turn off shuffle" : "Shuffle"
                button.setAccessibilityValue(button.isOn ? "On" : "Off")
            case .repeats:
                button.set(player.queue.repeats == .one ? "repeat.1" : "repeat", ["Repeat off", "Repeat all", "Repeat one"][Int(player.queue.repeats.rawValue)])
                button.hint = PlaybackMenus.repeatHint
                button.isOn = player.queue.repeats != .off
            case .fit: (button.isOn, button.hint) = (Picture.shared.fills, Picture.shared.fills ? "Fit in window" : "Zoom to fill")
            case .previous: button.isEnabled = player.queue.canStep.previous || player.now != nil
            case .next: button.isEnabled = player.hasNext
            case .fullScreen: button.set(isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", isFullScreen ? "Exit full screen" : "Enter full screen")
            default: break
            }
        }
    }

    // MARK: The rest of them

    /// For the button at the end, with what there was no room for, and for a secondary click, with what the buttons do as well.
    func menu(all: Bool) -> NSMenu { PlaybackMenus.short(Set(all ? TransportControl.allCases.filter(\.applies) : dropped)) }

    @objc private func showMore() { menu(all: false).drop(from: more, above: true) }
}

/// Words that can be pressed, and light up under the pointer.
class WordButton: NSButton {
    var points: CGFloat = 12
    var tint = NSColor.labelColor
    var pressing: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }

    init(_ help: String, _ action: @escaping () -> Void) {
        pressing = action
        super.init(frame: .zero)
        isBordered = false
        target = self
        self.action = #selector(pressed)
        toolTip = help
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { pressing() }

    /// `kind` is said before the words, for whoever hears them.
    func show(_ words: String, _ kind: String) {
        guard words != title else { return }
        attributedTitle = NSAttributedString(string: words, attributes: [.font: Typeface.digits(points, .medium), .foregroundColor: tint])
        setAccessibilityLabel(kind + words)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

/// How far it is and how long, as one button that switches to the time left.
private final class TimeButton: WordButton {
    private var follow: Set<AnyCancellable> = []

    init(_ width: CGFloat, _ height: CGFloat) {
        super.init("Switch between elapsed and remaining time") { Settings.shared.set("Player.TimeRemaining", !Settings.shared.bool("Player.TimeRemaining")) }
        size(width, height)
        let player = Player.shared
        player.$position.combineLatest(player.$duration).receive(on: RunLoop.main).sink { [weak self] in self?.show($0, $1) }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Player.TimeRemaining" { self?.show(player.position, player.duration) }
        }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }
    private func show(_ position: Int64, _ duration: Int64) { show(Times.left(position, duration) + (duration > 0 ? " / " + Format.time(duration) : ""), "Time: ") }
}
