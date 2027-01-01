import AppKit
import CoreImage

/// The top of an album, playlist or artist: its picture, soft behind and whole in front.
final class HeroView: NSView {
    static let height: CGFloat = 286
    /// Only what is known about it and its buttons, under covers that show the rest.
    var isCompact = false { didSet { if isCompact != oldValue { compact() } } }
    var height: CGFloat { isCompact ? 92 : Self.height }
    let cover: CoverView
    /// Lies behind the page, further down than the hero goes. The bar at the top puts it there.
    let backdrop = HeroBackdrop()
    /// The name as the artist writes it, in place of the title.
    private let logo = NSImageView()
    private var logoSize: [NSLayoutConstraint] = []
    private(set) var logoImage: NSImage?
    private var logoOf: String?
    private var looks: NSKeyValueObservation?
    private let tint = GradientView()
    private let isPerson: Bool
    private let title = label("", 34, .bold)
    private let subtitle: NSButton
    private let details = label("", 13, .regular, .secondaryLabelColor)
    private let words = label("", 13, .regular, .secondaryLabelColor)
    private var shown: String?
    let buttons: HeroButtons
    private let place = NSView()
    private let lift = NSView()
    private var video: LoopingCover?
    /// Which services it is on, over a corner of the cover.
    let logos = ServiceLogos()
    /// Told when its picture or title is another one.
    var changed: () -> Void = {}
    var titleText: String { title.stringValue }
    /// How far down the title begins.
    var titleTop: CGFloat {
        let shown: NSView = title.isHidden ? logo : title
        return bounds.height - shown.convert(shown.bounds, to: self).maxY
    }

    init(round: Bool, symbol: String, buttons: [NSView], link: @escaping () -> Void = {}) {
        cover = CoverView(symbol: symbol)
        self.buttons = HeroButtons(buttons)
        isPerson = round
        subtitle = ActionButton(title: "", image: nil, handler: link)
        subtitle.isBordered = false
        super.init(frame: .zero)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
        words.maximumNumberOfLines = 2
        words.lineBreakMode = .byWordWrapping
        words.cell?.truncatesLastVisibleLine = true
        let column = stack(.vertical, 4, [logo, title, subtitle, details, words, place])
        column.setCustomSpacing(10, after: logo)
        logo.isHidden = true
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.imageAlignment = .alignLeft
        logoSize = [logo.widthAnchor.constraint(equalToConstant: 1), logo.heightAnchor.constraint(equalToConstant: 1)]
        activate(logoSize[0], logoSize[1])
        column.setCustomSpacing(16, after: words)
        column.setCustomSpacing(16, after: details)
        column.detachesHiddenViews = true
        middle = column.centerYAnchor.constraint(equalTo: lift.centerYAnchor)
        self.column = column
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.shadowColor = .black.withAlphaComponent(0.35)
        lift.wantsLayer = true
        lift.shadow = shadow
        lift.add(cover)
        cover.fill(lift)
        lift.add(logos)
        activate(logos.leadingAnchor.constraint(equalTo: lift.leadingAnchor, constant: 10), logos.bottomAnchor.constraint(equalTo: lift.bottomAnchor, constant: -8),
                 logos.widthAnchor.constraint(equalToConstant: 40), logos.heightAnchor.constraint(equalToConstant: 16))
        add(tint, lift, column)
        tint.fill(self)
        coverSize = [lift.widthAnchor.constraint(equalToConstant: 190), lift.heightAnchor.constraint(equalToConstant: 190)]
        coverFoot = lift.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28)
        activate(coverSize[0], coverSize[1])
        activate(lift.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28), coverFoot,
                 column.leadingAnchor.constraint(equalTo: lift.trailingAnchor, constant: 24), column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
                 middle)
        place.heightAnchor.constraint(equalToConstant: 28).isActive = true
        hold()
        cover.imageChanged = { [weak self] in self?.changed() }
        refresh()
        // A logo in one shade of grey is another one on a light page than on a dark one.
        looks = observe(\.effectiveAppearance) { [weak self] _, _ in MainActor.assumeIsolated { self?.readLogo() } }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var middle: NSLayoutConstraint!
    private var coverSize: [NSLayoutConstraint] = []
    private var coverFoot: NSLayoutConstraint!
    private var column: NSStackView!

    private func compact() {
        for view in [lift, title, subtitle, words, logo, tint] as [NSView] { view.isHidden = true }
        lift.removeFromSuperview()
        activate(column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28), column.topAnchor.constraint(equalTo: topAnchor, constant: 18))
        column.setCustomSpacing(12, after: details)
    }

    /// Shows an artist's logo for their name, if they have one.
    func show(logoOf artist: String) {
        logoOf = artist
        readLogo()
    }

    private func readLogo() {
        guard let artist = logoOf, !isCompact else { return }
        let onLight = !Theme.isDark(self)
        Task {
            guard let image = await ServiceInfo.logo(artist: artist, onLight: onLight), logoOf == artist, onLight == !Theme.isDark(self) else { return }
            logoImage = image
            logo.image = image
            logo.isHidden = false
            title.isHidden = true
            logo.setAccessibilityElement(true)
            logo.setAccessibilityRole(.init(rawValue: "AXHeading"))
            logo.setAccessibilityLabel(titleText)
            needsLayout = true
            changed()
        }
    }

    private func hold() {
        place.add(buttons)
        activate(buttons.leadingAnchor.constraint(equalTo: place.leadingAnchor), buttons.trailingAnchor.constraint(equalTo: place.trailingAnchor),
                 buttons.centerYAnchor.constraint(equalTo: place.centerYAnchor))
    }

    /// The buttons lose their words where there is no room for them.
    override func layout() {
        // A small window leaves the words and buttons more of the room, and the cover less.
        let side: CGFloat = bounds.width < 560 ? 140 : 190, taken = side + 76
        if !isCompact, coverSize[0].constant != side {
            coverSize.forEach { $0.constant = side }
            coverFoot.constant = side < 190 ? -46 : -28
        }
        buttons.fit(bounds.width - (isCompact ? 56 : taken))
        if let size = logoImage?.size, size.width > 0, size.height > 0 {
            let scale = min(min(420, max(bounds.width - taken, 80)) / size.width, 76 / size.height)
            logoSize[0].constant = size.width * scale
            logoSize[1].constant = size.height * scale
        }
        super.layout()
    }

    /// Behind the page, for an artist or album with motion artwork, as long as pictures there are wanted.
    func show(header url: URL?) {
        guard !isCompact, Settings.shared.bool("Look.HeaderArt") else { return }
        backdrop.show(video: url)
    }

    /// The cover itself moves.
    func show(video url: URL?) {
        guard !isCompact else { return }
        if video == nil, url != nil {
            let made = LoopingCover(corners: nil)
            cover.add(made)
            made.fill(cover)
            video = made
        }
        video?.show(video: url)
    }

    /// The settings that say how it looks have changed.
    func refresh() {
        cover.isRound = isPerson && Settings.shared.string("Look.ArtistShape") == "Round"
        cover.needsLayout = true
        backdrop.isHidden = !Settings.shared.bool("Look.HeaderArt")
    }

    func set(title text: String, link: String?, details line: String, description: String? = nil) {
        title.stringValue = text
        subtitle.isHidden = isCompact || link?.isEmpty ?? true
        subtitle.attributedTitle = NSAttributedString(string: link ?? "", attributes: [.font: Typeface.font(16, .medium), .foregroundColor: NSColor.labelColor])
        details.stringValue = line
        if isCompact { return changed() }
        words.stringValue = description ?? ""
        words.isHidden = description?.isEmpty ?? true
        words.toolTip = description
        changed()
    }

    func show(art path: String?, picture: String? = nil) {
        // A page is read again whenever the library changes, and mostly has the same picture.
        let wanted = picture ?? path
        guard !isCompact else { return }
        guard wanted != shown || cover.image == nil else { return }
        shown = wanted
        if let picture, let image = NSImage.shared(file: picture, atMost: 1600) {
            cover.image = image
            backdrop.show(image, whole: isPerson)
        } else {
            cover.show(path)
            guard let path else { return backdrop.show(nil) }
            Task {
                let image = await Artwork.shared.picture(for: path, isPerson ? .large : .card)
                if shown == wanted { backdrop.show(image, whole: isPerson) }
            }
        }
    }

    /// Several covers, for a playlist without a picture of its own.
    func show(collage: [String]) {
        guard !isCompact, shown != collage.joined() else { return }
        shown = collage.joined()
        cover.show(GridItem(title: "", subtitle: "", art: nil, symbol: "music.note.list", collage: collage, open: {}))
        guard let first = collage.first else { return backdrop.show(nil) }
        Task { [shown] in
            let image = await Artwork.shared.picture(for: first, .card)
            if self.shown == shown { backdrop.show(image) }
        }
    }

    /// The covers of a playlist's songs behind the page, which now and then turn over or trade places.
    func show(grid songs: [Entry]) {
        guard !isCompact else { return }
        backdrop.show(grid: CoverGrid.covers(of: songs))
    }

    /// Its words and buttons settle in beside the cover, one after the other.
    func settle() {
        guard !isCompact else { return }
        for (place, part) in column.arrangedSubviews.filter({ !$0.isHidden }).enumerated() {
            Motion.slideIn(part, by: CGVector(dx: 48, dy: 0), seconds: Motion.settles + 0.06, after: Double(place) * 0.03)
        }
    }

    /// The colour of the cover, strongest at the top.
    func fade(into colour: NSColor?) {
        // A photo is to be seen, and goes into the colour of the page by itself.
        guard !isPerson, !isCompact else { return tint.colours = [] }
        tint.colours = colour.map { [$0.withAlphaComponent(0.8), $0.withAlphaComponent(0.35), $0.withAlphaComponent(0)] } ?? []
    }
}

/// A picture or video behind the top of a page, faint enough to read words on, which ends in nothing.
final class HeroBackdrop: NSView {
    static let height: CGFloat = 640
    /// How much of it is seen. A cover is soft and can be stronger than a photo behind words.
    private var level: Float = 0.45
    private let video = LoopingCover(corners: 0)
    private let picture = CALayer()
    private let edge = CAGradientLayer()
    private var turn = 0
    private let grid = CoverGrid()
    /// As wide as what is seen of the page, so that its middle is in the middle. Under the sidebars it goes on mirrored.
    private let left = MirrorView(past: .left), right = MirrorView(past: .right), stage = NSView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.opacity = level
        video.alphaValue = 0.32
        edge.colors = [NSColor.black.cgColor, NSColor.black.withAlphaComponent(0.55).cgColor, NSColor.clear.cgColor]
        layer?.mask = edge
        stage.wantsLayer = true
        stage.layer?.masksToBounds = true
        stage.layer?.addSublayer(picture)
        stage.add(grid, video)
        grid.fill(stage)
        video.fill(stage)
        grid.appeared = { [weak self] shown in
            guard let self, video.isHidden else { return }
            picture.opacity = shown ? 0 : level
        }
        right.add(stage)
        stage.fill(right)
        left.add(right)
        right.fill(left)
        add(left)
        activate(left.topAnchor.constraint(equalTo: topAnchor), left.bottomAnchor.constraint(equalTo: bottomAnchor),
                 left.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor), left.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor))
        // The still picture stays until the first of the video is there.
        video.appeared = { [weak self] in self?.picture.opacity = 0 }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Out of sight it need not play.
    var isInView = true { didSet { if isInView != oldValue { video.isPlaying = isInView; grid.isInView = isInView } } }

    func show(grid covers: [String]) { grid.show(covers) }

    func show(video url: URL?) {
        if url == nil { picture.opacity = grid.isShown ? 0 : level }
        video.show(video: url)
    }

    /// A photo stays as it is, and a cover becomes soft.
    func show(_ image: NSImage?, whole: Bool = false) {
        turn += 1
        let turn = turn
        level = whole ? 0.32 : 0.45
        if video.isHidden, !grid.isShown { picture.opacity = level }
        guard let image else { return picture.contents = nil }
        Task {
            let soft = await Task.detached { whole ? image.drawn : Self.soften(image) }.value
            guard turn == self.turn else { return }
            if Motion.isOn {
                let fade = CATransition()
                fade.duration = 0.3
                picture.add(fade, forKey: "fade")
            }
            picture.contents = soft
        }
    }

    /// Small first: it will be blurred, and this is much less to blur.
    private nonisolated static func soften(_ image: NSImage) -> CGImage? {
        guard let whole = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: whole)
        let scale = 160 / max(input.extent.width, input.extent.height, 1)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: 9).cropped(to: small.extent)
        return CIContext().createCGImage(soft, from: small.extent)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let middle = left.frame
        left.isOn = middle.minX > 0.5
        right.isOn = bounds.maxX - middle.maxX > 0.5
        picture.frame = CGRect(origin: .zero, size: middle.size)
        edge.frame = bounds
        // Inside a table the layers are upside down.
        let flipped = layer?.contentsAreFlipped() ?? false
        edge.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        edge.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        CATransaction.commit()
    }
}

/// A list of songs under a hero, with the colours of its cover.
class HeroPage: SongListPage {
    var hero: HeroView!
    var tintSetting: String { "Look.AlbumTint" }
    private var colour: NSColor?
    private var followed: String?
    private var watching: NSKeyValueObservation?
    override var topInset: CGFloat { 0 }

    override func loadView() {
        super.loadView()
        if !isBelow { HeroTop.attach(hero, to: scroll, of: self) }
        paint()
        watching = view.observe(\.effectiveAppearance) { [weak self] _, _ in MainActor.assumeIsolated { self?.paint() } }
    }

    /// Apple's own colour for a page.
    func follow(colour found: NSColor) {
        followed = "\0"
        colour = found
        paint()
    }

    func follow(art path: String?) {
        guard let path, path != followed else { return }
        followed = path
        Task {
            let found = await Artwork.shared.accent(of: path)
            guard path == followed else { return }
            colour = found
            paint()
        }
    }

    /// As above, for a picture that is no song's.
    func follow(picture file: String) {
        guard file != followed else { return }
        followed = file
        Task {
            let found = await Artwork.shared.accent(ofPicture: file)
            guard file == followed else { return }
            colour = found
            paint()
        }
    }

    private func paint() {
        // The theme goes by the cover first, as the tint is made for one or the other.
        if Settings.shared.bool("Player.AdaptiveAppTheme"), let colour {
            let isLight = (try? Core.call("colour.isLight", ["colour": colour.rgb])).flatMap(Core.object) as? Bool ?? false
            suited = NSAppearance(named: isLight ? .aqua : .darkAqua)
        } else {
            suited = nil
        }
        let dark = suited.map { $0.name == .darkAqua } ?? Theme.isDark(view)
        let page = Theme.page(colour, dark: dark, setting: tintSetting)
        if page != glaze { glaze = page }
        hero.fade(into: page)
    }

    override func looksChanged() {
        super.looksChanged()
        hero.refresh()
        paint()
    }

    func buttons(extra: [NSView] = []) -> [NSView] {
        let add = PullButton("Add To", "plus") { [weak self] in Actions.addToMenu(self?.paths ?? []) }
        return [commandButton("Play", "play.fill", primary: true) { [weak self] in Player.shared.play(self?.paths ?? []) },
                commandButton("Shuffle", "shuffle") { [weak self] in Player.shared.play(self?.paths ?? [], shuffled: true) }, add] + extra
    }

    func moreButton(_ menu: @escaping () -> NSMenu?) -> NSButton {
        PullButton("More", "ellipsis") { menu()?.taken ?? [] }
    }

    /// The hero, what comes between, and the title of the songs.
    func header(_ title: String?, shelves: [NSView] = []) {
        above = (title, shelves)
        layHeader(title, shelves)
    }

    private func layHeader(_ title: String?, _ shelves: [NSView]) {
        shownTitle = title
        let holder = NSView()
        hero.isCompact = isBelow
        holder.add(hero)
        activate(hero.topAnchor.constraint(equalTo: holder.topAnchor), hero.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                 hero.trailingAnchor.constraint(equalTo: holder.trailingAnchor), hero.heightAnchor.constraint(equalToConstant: hero.height))
        let height = Self.pile(shelves, in: holder, from: hero.height)
        if let title {
            let words = label(title, 18, .semibold)
            words.setAccessibilityRole(.init(rawValue: "AXHeading"))
            holder.add(words)
            activate(words.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 28), words.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -8))
        }
        setHeader(holder, height: height + (title == nil ? 0 : 38))
    }

    func footer(_ shelves: [NSView]) {
        below = shelves
        layFooter(shelves)
    }

    private var above: (title: String?, shelves: [NSView]) = (nil, []), below: [NSView] = []
    private var isSifted = false
    private var shownTitle: String?

    override func sift(hasSongs: Bool) -> Bool {
        guard !wanted.isEmpty || isSifted else { return false }
        isSifted = !wanted.isEmpty
        // A shelf without cards is the title of the songs.
        func left(_ shelf: Shelf) -> Bool { shelf.isEmpty ? hasSongs || wanted.isEmpty : shelf.sift(wanted) }
        func left(_ views: [NSView]) -> [NSView] {
            views.flatMap { view -> [NSView] in
                if view is AlbumCredits { return wanted.isEmpty ? [view] : [] }
                if let both = view as? Highlights {
                    let found = [both.first, both.second].filter(left)
                    return found.count == 2 ? [Highlights(both.first, both.second)] : found
                }
                return (view as? Shelf).map(left) == false ? [] : [view]
            }
        }
        let top = left(above.shelves), bottom = left(below)
        let title = hasSongs || wanted.isEmpty ? above.title : nil
        // Without shelves it is often the header that it was.
        if !above.shelves.isEmpty || title != shownTitle { layHeader(title, top) }
        layFooter(bottom)
        return !(top + bottom).isEmpty
    }

    private func layFooter(_ shelves: [NSView]) {
        guard !shelves.isEmpty else { return setFooter(nil, height: 0) }
        let holder = NSView()
        let height = Self.pile(shelves, in: holder, from: 0)
        setFooter(holder, height: height)
    }

    private static func pile(_ shelves: [NSView], in holder: NSView, from top: CGFloat) -> CGFloat {
        var y = top
        for shelf in shelves {
            let height = (shelf as? Shelf)?.height ?? (shelf as? Highlights)?.height ?? (shelf as? AlbumCredits)?.height ?? 0
            holder.add(shelf)
            activate(shelf.topAnchor.constraint(equalTo: holder.topAnchor, constant: y), shelf.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                     shelf.trailingAnchor.constraint(equalTo: holder.trailingAnchor), shelf.heightAnchor.constraint(equalToConstant: height))
            y += height
        }
        return y
    }
}

/// A long text about an artist or an album, in a popover.
final class ReadingView: NSViewController {
    private struct Piece: Decodable { var text: String; var isBold: Bool; var isItalic: Bool; var isLineBreak: Bool }
    private let heading: String
    private let text: NSAttributedString

    init(_ heading: String, _ text: String) {
        self.heading = heading
        self.text = Self.styled(text)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Services write with a few tags, which the core reads.
    static func styled(_ text: String) -> NSAttributedString {
        let pieces = (try? Core.decode([Piece].self, Core.call("artists.biography", ["html": text]))) ?? [Piece(text: text, isBold: false, isItalic: false, isLineBreak: false)]
        let made = NSMutableAttributedString()
        for piece in pieces {
            var font = Typeface.font(13, piece.isBold ? .semibold : .regular)
            if piece.isItalic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            made.append(NSAttributedString(string: piece.isLineBreak ? "\n" : piece.text, attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        }
        return made
    }

    override func loadView() {
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 10))
        field.isEditable = false
        field.drawsBackground = false
        field.textContainerInset = NSSize(width: 0, height: 0)
        field.textContainer?.lineFragmentPadding = 0
        field.isVerticallyResizable = true
        field.autoresizingMask = [.width]
        field.textStorage?.setAttributedString(text)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = field
        let height = text.boundingRect(with: NSSize(width: 370, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        scroll.size(380, min(max(height + 8, 40), 320))
        let column = stack(.vertical, 10, [label(heading, 15, .semibold), scroll])
        view = NSView()
        view.add(column)
        column.fill(view, 16)
    }

    static func open(_ heading: String, _ text: String, from view: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = ReadingView(heading, text)
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }
}
