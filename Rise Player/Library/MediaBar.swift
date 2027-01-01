import AppKit
import Combine

/// What is playing, over the bottom of every page: its picture at the left, and beside that its names, the seek bar and the buttons
/// the listener put there.
final class MediaBar: NSView {
    static let height: CGFloat = 128
    private static let coverSide: CGFloat = 104

    private let glass = GlassView()
    /// The colour of the cover, over the glass so that it is there in a window behind others too.
    private let wash = FillView(corners: 20)
    private let cover = BarCover()
    private let names = AreaButton("Open Now Playing") { RootViewController.current?.showPlayer() }
    private let title = label("", 14, .semibold)
    private let artist = LinkField()
    private let elsewhere = label("", 12)
    private let seek = SeekBar()
    private let times = Times()
    private let row = TransportRow(.mini)
    private var coverWidth: NSLayoutConstraint!
    private var follow: Set<AnyCancellable> = []
    /// Which panel is open over the page.
    var panel: NowPlayingViewController.Panel? { didSet { row.panel = panel } }

    init() {
        super.init(frame: .zero)
        glass.cornerRadius = 20
        let inside = NSView()
        glass.show(inside)
        add(glass)
        glass.fill(self)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true

        let second = stack(.horizontal, 0, [artist, elsewhere])
        let words = stack(.vertical, 2, [title, second])
        names.add(words)
        let line = times.line(seek, spacing: 4)
        inside.add(wash, cover, names, line, row)
        wash.fill(inside)
        coverWidth = cover.widthAnchor.constraint(equalToConstant: Self.coverSide)
        // The bar is as wide as the window lets it be, whatever is in it.
        for view in [names, words, row] as [NSView] { view.setContentHuggingPriority(.init(1), for: .horizontal) }
        activate(coverWidth, cover.heightAnchor.constraint(equalToConstant: Self.coverSide), cover.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 12), cover.centerYAnchor.constraint(equalTo: inside.centerYAnchor),
                 words.leadingAnchor.constraint(equalTo: names.leadingAnchor, constant: 7), words.trailingAnchor.constraint(lessThanOrEqualTo: names.trailingAnchor, constant: -7), words.centerYAnchor.constraint(equalTo: names.centerYAnchor),
                 names.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 7), names.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -9),
                 names.topAnchor.constraint(equalTo: inside.topAnchor, constant: 9), names.heightAnchor.constraint(equalToConstant: 42),
                 line.leadingAnchor.constraint(equalTo: names.leadingAnchor), line.trailingAnchor.constraint(equalTo: names.trailingAnchor), line.bottomAnchor.constraint(equalTo: row.topAnchor, constant: -5),
                 row.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -12), row.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -11))
        cover.pressing = { RootViewController.current?.showPlayer() }
        cover.reshaped = { [weak self] in self?.shape(animated: true) }

        let player = Player.shared
        player.$now.receive(on: RunLoop.main).sink { [weak self] now in if let now { self?.show(now) } }.store(in: &follow)
        player.$castsTo.receive(on: RunLoop.main).sink { [weak self] _ in self?.showDevice() }.store(in: &follow)
        player.$videoSize.receive(on: RunLoop.main).sink { [weak self] _ in self?.shape(animated: true) }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.tint() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let key = note.object as? String, key.hasPrefix("Look.") || key == "Player.AccentColour" else { return }
            self?.tint()
            self?.cover.restyle()
        }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var shown: String?

    private func show(_ now: NowPlaying) {
        if let shown, shown != now.path { [title, artist].forEach { Motion.crossfade($0, seconds: 0.25) } }
        shown = now.path
        title.stringValue = now.title
        artist.stringValue = now.artistAlbum
        artist.isHidden = now.artistAlbum.isEmpty
        artist.open = {
            let known = Library.shared.recent()?.rows(for: [now.path]).first
            if let name = known.flatMap({ Library.shared.recent()?.artists(of: $0).first }) { Actions.openArtist(name) }
        }
        names.setAccessibilityLabel([now.title, now.artistAlbum].filter { !$0.isEmpty }.joined(separator: ", "))
        cover.show(now)
        showDevice()
        shape(animated: false)
        tint()
    }

    private func showDevice() {
        let device = Player.shared.castsTo
        elsewhere.isHidden = device == nil
        elsewhere.stringValue = device.map { (artist.isHidden ? "" : "  •  ") + "Playing on \($0)" } ?? ""
        elsewhere.textColor = Theme.accentForWords
    }

    /// Its picture, for the one that flies to Now Playing and back.
    var flight: (view: NSView, image: NSImage?, frame: NSRect) { (cover, cover.shownImage, cover.convert(cover.bounds, to: nil)) }

    // MARK: The picture

    /// How wide a picture of this shape is at a height: a square one stays square, and a wide one leaves room for the rest of the bar.
    static func width(_ height: CGFloat, aspect: CGFloat, of bar: CGFloat) -> CGFloat {
        guard aspect > 0, abs(aspect - 1) > 0.06 else { return height }
        return min(height * min(max(aspect, 9 / 16), 2.4), max(height, bar * 0.36)).rounded()
    }

    private func shape(animated: Bool) {
        let size = Player.shared.videoSize, picture = cover.pictureSize
        let shown = Player.shared.now?.isVideo == true && size.height > 0 ? size : picture
        let width = Self.width(Self.coverSide, aspect: shown.height > 0 ? shown.width / shown.height : 1, of: bounds.width)
        guard width != coverWidth.constant else { return }
        if animated, window != nil { Motion.run(0.26, { coverWidth.animator().constant = width }) } else { coverWidth.constant = width }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        shape(animated: false)
    }

    private func tint() {
        showDevice()
        let settings = Settings.shared, isVideo = Player.shared.now?.isVideo ?? false
        guard settings.bool("Look.Tint"), settings.bool(isVideo ? "Look.VideoTint" : "Look.BarTint"), let accent = Player.shared.accent else { return paint(nil) }
        let args: JSON = ["colour": accent.rgb, "lightTheme": !Theme.isDark(self), "tone": settings.string("Look.TintColour").lowercased()]
        let colour = ((try? Core.call("colour.barTint", args)).flatMap(Core.object) as? NSNumber).map { NSColor(rgb: $0.intValue) }
        paint(colour?.withAlphaComponent(0.7))
    }

    private func paint(_ colour: NSColor?) {
        guard colour != wash.colour else { return }
        if Motion.isOn, window != nil {
            let fade = CATransition()
            fade.duration = 0.4
            wash.layer?.add(fade, forKey: "fade")
        }
        wash.colour = colour
    }

    override func viewDidChangeEffectiveAppearance() { tint() }

    // MARK: Menus

    /// What can be done with the song, and then with how it plays.
    static func menu() -> NSMenu {
        let made = NSMenu()
        if let now = Player.shared.now, let entry = Library.shared.current()?.rows(for: [now.path]).first {
            made.autoenablesItems = false
            // It plays already, so what is left is where it goes and what it is.
            for item in Actions.menu([entry], play: {}).items.dropFirst() {
                item.menu?.removeItem(item)
                made.addItem(item)
            }
            if made.items.first?.isSeparatorItem == true { made.removeItem(at: 0) }
            made.addItem(.separator())
        }
        // Some of it is in the song's own menu already.
        let titles = Set(made.items.map(\.title))
        for item in PlaybackMenus.short() where item.isSeparatorItem ? made.items.last?.isSeparatorItem == false : !titles.contains(item.title) { made.addItem(item) }
        return made
    }

    /// The picture and the names have the menu of the song, and the rest of the bar that of its buttons.
    override func menu(for event: NSEvent) -> NSMenu? {
        let isSong = [cover, names].contains { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) }
        return isSong ? Self.menu() : row.menu(all: true)
    }
}

/// A part of the bar that is one button, whatever is drawn on it. A link on it stays a link.
class AreaButton: NSButton {
    var pressing: () -> Void

    init(_ help: String, _ action: @escaping () -> Void) {
        pressing = action
        super.init(frame: .zero)
        title = ""
        isBordered = false
        target = self
        self.action = #selector(pressed)
        toolTip = help
        setAccessibilityLabel(help)
        setAccessibilityHelp(help)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { pressing() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func draw(_ dirtyRect: NSRect) {}
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit is LinkField ? hit : hit == nil ? nil : self
    }
}

/// The picture of what plays, which opens Now Playing. It says so under the pointer, and tells when something is on its way.
private final class BarCover: AreaButton {
    private let picture = CoverView()
    private let logos = ServiceLogos()
    private let sign = FillView(.black.withAlphaComponent(0.55), corners: 18)
    private let spinner = NSProgressIndicator()
    private var isHovered = false { didSet { dress() } }
    private var follow: Set<AnyCancellable> = []
    var reshaped: () -> Void = {}
    var shownImage: NSImage? { picture.image }
    var pictureSize: NSSize { picture.image?.size ?? .zero }

    init() {
        super.init("Open Now Playing") {}
        let open = NSImageView(image: symbol("arrow.up.left.and.arrow.down.right", 14, .semibold))
        open.contentTintColor = .white
        sign.add(open)
        sign.size(36, 36)
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        add(picture, logos, sign, spinner)
        picture.fill(self)
        spinner.size(32, 32)
        activate(open.centerXAnchor.constraint(equalTo: sign.centerXAnchor), open.centerYAnchor.constraint(equalTo: sign.centerYAnchor), sign.centerXAnchor.constraint(equalTo: centerXAnchor), sign.centerYAnchor.constraint(equalTo: centerYAnchor),
                 spinner.centerXAnchor.constraint(equalTo: centerXAnchor), spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
                 logos.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), logos.topAnchor.constraint(equalTo: topAnchor, constant: 6), logos.heightAnchor.constraint(equalToConstant: 16), logos.widthAnchor.constraint(equalToConstant: 40))
        picture.imageChanged = { [weak self] in self?.reshaped() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        Player.shared.$isBusy.receive(on: RunLoop.main).sink { [weak self] _ in self?.dress() }.store(in: &follow)
        dress()
    }

    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func dress() {
        let isBusy = Player.shared.isBusy
        picture.alphaValue = isBusy ? 0.6 : 1
        isBusy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        Motion.show(sign, isHovered && !isBusy)
    }

    func show(_ now: NowPlaying) {
        picture.symbol = now.isVideo ? "film" : "music.note"
        picture.show(now.path, large: true)
        logos.show(Library.shared.recent()?.rows(for: [now.path]).first?.source ?? 0)
    }

    func restyle() {
        picture.needsLayout = true
        if let now = Player.shared.now { show(now) }
    }
}

final class VolumeSlider: NSSlider {
    private var follow: Set<AnyCancellable> = []

    static func symbol(_ level: Int, _ muted: Bool) -> String {
        muted || level == 0 ? "speaker.slash.fill" : level < 34 ? "speaker.wave.1.fill" : level < 67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    init() {
        super.init(frame: .zero)
        controlSize = .small
        minValue = 0
        maxValue = 100
        isContinuous = true
        target = self
        action = #selector(moved)
        setAccessibilityLabel("Volume")
        Player.shared.$volume.combineLatest(Player.shared.$isMuted).receive(on: RunLoop.main).sink { [weak self] level, muted in
            guard let self else { return }
            let isMac = Player.shared.showsMacVolume
            maxValue = Double(100 + (isMac ? 0 : Settings.shared.int("Player.Volume.BoostPercent")))
            integerValue = muted ? 0 : level
            isEnabled = !isMac || MacVolume.percent != nil
            toolTip = isMac ? "Your Mac’s volume, which Apple Music uses: \(level)%" : "Volume \(level)%"
        }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func moved() { Player.shared.setVolume(integerValue) }

    static func turn(_ event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        let step = event.hasPreciseScrollingDeltas ? Int((event.scrollingDeltaY / 2).rounded(.awayFromZero)) : (event.scrollingDeltaY > 0 ? 5 : -5)
        Player.shared.setVolume(Player.shared.volume + step)
    }

    override func scrollWheel(with event: NSEvent) { Self.turn(event) }
}
