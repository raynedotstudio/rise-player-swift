import AppKit
import Combine

/// The cover of the song, in its glow, with what it is beside or below it.
final class CoverStage: NSView {
    private let player = Player.shared
    private let settings = Settings.shared
    private let glow = Glow()
    private let lift = NSView()
    private let cover = CoverView()
    private let moving = LoopingCover()
    private let heading = label("", 30, .bold)
    private let artist = ActionButton(title: "", image: nil) { CoverStage.openArtist() }
    private let album = ActionButton(title: "", image: nil) { CoverStage.openAlbum() }
    private let words: NSStackView
    private var beside: [NSLayoutConstraint] = []
    private var below: [NSLayoutConstraint] = []
    private var side: NSLayoutConstraint!
    private var isBelow: Bool?
    private var follow: Set<AnyCancellable> = []

    var coverFrame: NSRect { lift.frame }
    var picture: NSView { lift }
    var image: NSImage? { cover.image }

    func fade(words level: CGFloat, glow light: CGFloat) {
        words.alphaValue = level
        glow.alphaValue = light
    }

    private var shown: String?

    init() {
        words = stack(.vertical, 6, [heading, artist, album])
        super.init(frame: .zero)
        cover.pictureSize = .large
        lift.wantsLayer = true
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 30
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.shadowColor = .black.withAlphaComponent(0.4)
        lift.shadow = shadow
        lift.add(cover, moving)
        cover.fill(lift)
        moving.fill(lift)
        heading.maximumNumberOfLines = 3
        heading.lineBreakMode = .byWordWrapping
        heading.cell?.truncatesLastVisibleLine = true
        for button in [artist, album] {
            button.isBordered = false
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            (button.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        }
        add(glow, lift, words)
        glow.fill(lift)
        side = lift.widthAnchor.constraint(equalToConstant: 320)
        activate(side, lift.heightAnchor.constraint(equalTo: lift.widthAnchor), lift.centerYAnchor.constraint(equalTo: centerYAnchor).with(.defaultHigh))
        let pair = NSLayoutGuide()
        addLayoutGuide(pair)
        beside = [pair.centerXAnchor.constraint(equalTo: centerXAnchor), pair.leadingAnchor.constraint(equalTo: lift.leadingAnchor),
                  pair.trailingAnchor.constraint(equalTo: words.trailingAnchor), words.leadingAnchor.constraint(equalTo: lift.trailingAnchor, constant: 40),
                  words.centerYAnchor.constraint(equalTo: lift.centerYAnchor), words.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
                  words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)]
        below = [lift.centerXAnchor.constraint(equalTo: centerXAnchor), lift.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -56),
                 words.topAnchor.constraint(equalTo: lift.bottomAnchor, constant: 26), words.centerXAnchor.constraint(equalTo: centerXAnchor),
                 words.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48)]

        player.$isPlaying.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] playing in
            guard let self else { return }
            moving.isPlaying = playing
            fit(playing: playing, animated: window != nil)
        }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in if let now = Player.shared.now { self?.show(now) } }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            guard let self, (note.object as? String)?.hasPrefix("Look.") == true, let now = player.now else { return }
            show(now)
            needsLayout = true
        }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The next song comes in from the side it is on in the queue.
    func show(_ now: NowPlaying) {
        if let shown, shown != now.path, window != nil {
            let isBack = Player.shared.queue.upNext.contains { Player.shared.queue.files[$0] == shown }
            let by = CGVector(dx: isBack ? -28 : 28, dy: 0)
            [lift, words].forEach { Motion.slideIn($0, by: by, seconds: 0.32) }
        }
        shown = now.path
        heading.stringValue = now.title
        Self.set(artist, now.artist, 17, Theme.accentForWords)
        artist.isHidden = now.artist.isEmpty || !settings.bool("Look.PlayingArtist")
        Self.set(album, now.album, 14, .secondaryLabelColor)
        album.isHidden = now.album.isEmpty || !settings.bool("Look.PlayingAlbum")
        cover.show(now.path)
        moving.show(now)
    }

    private static func set(_ button: NSButton, _ text: String, _ size: CGFloat, _ colour: NSColor) {
        button.attributedTitle = NSAttributedString(string: text, attributes: [.font: Typeface.font(size, .medium), .foregroundColor: colour])
        button.setAccessibilityLabel(text)
    }

    private var full: CGFloat {
        let most: CGFloat = ["Small": 240, "Large": 420][settings.string("Look.PlayingCover")] ?? 320
        let room = bounds.height - (isBelow == true ? 190 : 60)
        return max(120, min(most, room, bounds.width * (isBelow == true ? 0.8 : 0.44)))
    }

    private func fit(playing: Bool, animated: Bool) {
        guard bounds.width > 0 else { return }
        let wanted = (full * (!playing && settings.bool("Look.ShrinkWhenPaused") ? 0.9 : 1)).rounded()
        guard side.constant != wanted else { return }
        guard animated, Motion.isOn else { return side.constant = wanted }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            side.animator().constant = wanted
        }
    }

    override func layout() {
        let chosen = settings.string("Look.PlayingDetails")
        let should = chosen == "Below" || chosen != "Beside" && bounds.width < 700
        if isBelow != should {
            isBelow = should
            NSLayoutConstraint.deactivate(should ? beside : below)
            NSLayoutConstraint.activate(should ? below : beside)
            heading.alignment = should ? .center : .left
            words.alignment = should ? .centerX : .leading
        }
        fit(playing: player.isPlaying, animated: false)
        super.layout()
    }

    private static func openArtist() {
        guard let now = Player.shared.now else { return }
        let first = Library.shared.current().flatMap { catalog in catalog.rows(for: [now.path]).first.map(catalog.artists) }?.first
        RootViewController.current?.go(.artist(first ?? now.artist))
    }

    private static func openAlbum() {
        guard let now = Player.shared.now, let song = Library.shared.current()?.rows(for: [now.path]).first else { return }
        Actions.openAlbum(of: song)
    }
}
