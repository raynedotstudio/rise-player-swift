import AppKit

/// The buttons of a hero. They lose their words where there is no room for them, and are one row that moves
/// between the hero and the bar at the top.
final class HeroButtons: NSStackView {
    private let worded: [NSButton]

    init(_ views: [NSView]) {
        worded = views.compactMap { $0 as? NSButton }.filter { $0.image != nil }
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 8
        views.forEach(addArrangedSubview)
        setClippingResistancePriority(.init(200), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// As wide as they are with all their words.
    private var needed: CGFloat {
        let shown = arrangedSubviews.filter { !$0.isHidden }
        return shown.reduce(CGFloat(max(shown.count - 1, 0)) * spacing) { sum, view in
            guard let button = view as? NSButton, button.image != nil else { return sum + view.fittingSize.width }
            let was = button.imagePosition
            button.imagePosition = .imageLeading
            defer { button.imagePosition = was }
            return sum + button.intrinsicContentSize.width
        }
    }

    func fit(_ room: CGFloat) {
        let position: NSControl.ImagePosition = needed > room ? .imageOnly : .imageLeading
        for button in worded where button.imagePosition != position {
            button.imagePosition = position
            button.toolTip = position == .imageOnly ? button.title.trimmingCharacters(in: .whitespaces) : nil
        }
    }
}

/// The cover, title and buttons of an album, playlist or artist on one line at the top, from when the hero has
/// scrolled that far under it.
final class StickyBar: NSView {
    static let height: CGFloat = 98
    private let hero: HeroView
    private let back = SoftEdge()
    private let cover = CoverView()
    private let title = label("", 20, .bold)
    private let logo = NSImageView()
    /// The name, as words or as the logo.
    private let words = NSView()
    private var behind: NSLayoutConstraint?
    private var watching: Any?
    private weak var scroll: NSScrollView?
    private(set) var isShown = false

    /// Puts one over a page that has the hero at its top.
    @discardableResult
    static func attach(_ hero: HeroView, to scroll: NSScrollView, in view: NSView) -> StickyBar {
        let bar = StickyBar(hero, scroll), behind = hero.backdrop
        behind.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(behind, positioned: .below, relativeTo: scroll)
        let top = behind.topAnchor.constraint(equalTo: view.topAnchor)
        bar.behind = top
        activate(top, behind.leadingAnchor.constraint(equalTo: view.leadingAnchor), behind.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 behind.heightAnchor.constraint(equalToConstant: HeroBackdrop.height))
        view.add(bar)
        activate(bar.topAnchor.constraint(equalTo: view.topAnchor), bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
                 bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor), bar.heightAnchor.constraint(equalToConstant: height))
        return bar
    }

    private init(_ hero: HeroView, _ scroll: NSScrollView) {
        self.hero = hero
        self.scroll = scroll
        super.init(frame: .zero)
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.setAccessibilityElement(false)
        for view in [title, logo] { words.addSubview(view) }
        for view in [cover, words] as [NSView] { addSubview(view) }
        for view in [cover, words] as [NSView] { view.alphaValue = 0 }
        isHidden = true
        hero.changed = { [weak self] in self?.mirror() }
        scroll.contentView.postsBoundsChangedNotifications = true
        watching = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { watching.map(NotificationCenter.default.removeObserver) }
    override var isFlipped: Bool { true }

    /// What is behind it is not to be clicked through it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isShown else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? self : hit
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let superview { back.lay(in: superview, under: self) }
    }

    /// Wider than the page, as it would be darker along the sides where there is nothing to blur.
    private func edge(_ height: CGFloat) {
        guard let superview else { return }
        let tall = height + SoftEdge.reach, top = superview.isFlipped ? frame.minY : frame.maxY - tall
        back.place(NSRect(x: -40, y: top, width: superview.bounds.width + 80, height: tall))
    }

    /// What the window takes on behind it.
    var glaze: NSColor? { didSet { back.colour = glaze } }

    private func scrolled() {
        guard let scroll else { return }
        let offset = scroll.contentView.bounds.minY + scroll.contentInsets.top
        // What is behind goes along at half the pace, and is away before the page comes to its end.
        behind?.constant = -max(offset, 0) * (Motion.isOn ? 0.5 : 1)
        hero.backdrop.isInView = offset < HeroBackdrop.height
        // The title is up to where this one is by then.
        show(offset > max(hero.titleTop - 58, 40))
    }

    /// The picture, the name and the buttons are one of each, which go between the hero and the bar.
    private func show(_ wanted: Bool) {
        guard wanted != isShown else { return }
        isShown = wanted
        let buttons = hero.buttons, each = buttons.arrangedSubviews.filter { !$0.isHidden }
        let from = wanted ? hero.movable.cover.convert(hero.movable.cover.bounds, to: nil) : cover.convert(cover.bounds, to: nil)
        let name = wanted ? hero.nameFrame : title.convert(title.bounds, to: nil)
        let were = each.map { $0.convert($0.bounds, to: nil) }
        if wanted {
            mirror()
            isHidden = false
            hero.holdsButtons = false
            addSubview(buttons)
            buttons.translatesAutoresizingMaskIntoConstraints = true
        } else {
            hero.holdsButtons = true
        }
        for view in [cover, words] { view.alphaValue = wanted ? 1 : 0 }
        for view in [hero.movable.cover, hero.movable.name] { view.alphaValue = wanted ? 0 : 1 }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if !wanted { hero.layoutSubtreeIfNeeded() }
        buttons.layoutSubtreeIfNeeded()
        if window != nil {
            Motion.glide(wanted ? cover : hero.movable.cover, from: from, scaled: true)
            Motion.glide(wanted ? words : hero.movable.name, from: name, scaled: true)
            for (button, was) in zip(each, were) { Motion.glide(button, from: was) }
        }
        back.show(wanted, animated: window != nil)
        Motion.run(window == nil ? 0 : 0.2, {}, then: { [weak self] in if self?.isShown == false { self?.isHidden = true } })
    }

    private func mirror() {
        title.stringValue = hero.titleText
        logo.image = hero.logoImage
        logo.isHidden = logo.image == nil
        title.alphaValue = logo.isHidden ? 1 : 0
        cover.symbol = hero.cover.symbol
        cover.isRound = hero.cover.isRound
        cover.image = hero.cover.image
        needsLayout = true
    }

    override func layout() {
        super.layout()
        edge(bounds.height)
        cover.frame = NSRect(x: 24, y: 55, width: 34, height: 34)
        let start: CGFloat = 70, room = bounds.width - start - 24
        var wanted = ceil(title.intrinsicContentSize.width) + 4
        if let size = logo.image?.size, size.height > 0 { wanted = ceil(size.width * min(32 / size.height, 200 / size.width)) }
        func put(_ width: CGFloat) {
            words.frame = NSRect(x: start, y: 56, width: width, height: 32)
            title.frame = NSRect(x: 0, y: 3, width: width, height: 26)
            logo.frame = words.bounds
        }
        guard isShown else { return put(max(min(wanted, room), 40)) }
        // The title goes first, down to a third of the line. Then the buttons lose their words.
        let buttons = hero.buttons
        buttons.fit(room - min(wanted, max(room / 3, 120)) - 20)
        let width = min(ceil(buttons.fittingSize.width), room - 60)
        let name = max(min(wanted, room - width - 20), 40)
        put(name)
        // They are what can be done with it, so they stay at the start of the line as they are in the hero.
        buttons.frame = NSRect(x: start + name + 20, y: 58, width: width, height: 28)
    }
}
