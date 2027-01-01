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
        // More than the words beside them hug theirs: a row no wider than a short title has buttons that are seen but cannot be pressed.
        setClippingResistancePriority(.init(490), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// As wide as they are with all their words.
    private var needed: CGFloat { width(.imageLeading) }

    private func width(_ position: NSControl.ImagePosition) -> CGFloat {
        let shown = arrangedSubviews.filter { !$0.isHidden }
        return shown.reduce(CGFloat(max(shown.count - 1, 0)) * spacing) { sum, view in
            guard let button = view as? NSButton, button.image != nil else { return sum + view.fittingSize.width }
            let arrow: CGFloat = position == .imageOnly && (button as? PullButton)?.hasArrow == false ? 24 : 0
            return sum + ButtonWidths.width(button, position) + arrow
        }
    }

    func fit(_ room: CGFloat) {
        let position: NSControl.ImagePosition = needed > room ? .imageOnly : .imageLeading
        for button in worded where button.imagePosition != position {
            button.imagePosition = position
            button.toolTip = position == .imageOnly ? button.title.trimmingCharacters(in: .whitespaces) : nil
        }
        // And their arrows, before any of them would be out of sight.
        let arrows = position != .imageOnly || width(.imageOnly) <= room
        for case let menu as PullButton in worded { menu.hasArrow = arrows }
        let gap: CGFloat = arrows ? 8 : 4
        if spacing != gap { spacing = gap }
    }
}

/// What a page with a hero does as it is scrolled: what is behind it goes along at half the pace, and once the name is gone the window has that
/// in its toolbar, and what can be done with the page as well.
final class HeroTop: NSView {
    private let hero: HeroView
    private weak var page: PageViewController?
    private let back = SoftEdge()
    private var behind: NSLayoutConstraint?
    private var watching: Any?
    private weak var scroll: NSScrollView?
    private(set) var isShown = false
    var name: String { hero.titleText }

    /// For a page that has the hero at its top.
    static func attach(_ hero: HeroView, to scroll: NSScrollView, of page: PageViewController) {
        let top = HeroTop(hero, scroll, page), behind = hero.backdrop, view = page.view
        behind.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(behind, positioned: .below, relativeTo: scroll)
        let start = behind.topAnchor.constraint(equalTo: view.topAnchor)
        top.behind = start
        activate(start, behind.leadingAnchor.constraint(equalTo: view.leadingAnchor), behind.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 behind.heightAnchor.constraint(equalToConstant: HeroBackdrop.height))
        view.add(top)
        activate(top.topAnchor.constraint(equalTo: view.topAnchor), top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 top.trailingAnchor.constraint(equalTo: view.trailingAnchor), top.heightAnchor.constraint(equalToConstant: 54))
        page.heroTop = top
    }

    private init(_ hero: HeroView, _ scroll: NSScrollView, _ page: PageViewController) {
        self.hero = hero
        self.scroll = scroll
        self.page = page
        super.init(frame: .zero)
        hero.changed = { [weak self] in self?.page?.titleMoved() }
        setAccessibilityElement(false)
        scroll.contentView.postsBoundsChangedNotifications = true
        watching = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { watching.map(NotificationCenter.default.removeObserver) }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let superview { back.lay(in: superview, under: self) }
    }

    /// What the window takes on behind it.
    var glaze: NSColor? { didSet { back.colour = glaze } }

    override func layout() {
        super.layout()
        guard let superview else { return }
        let tall = bounds.height + SoftEdge.reach, top = superview.isFlipped ? frame.minY : frame.maxY - tall
        back.place(NSRect(x: -40, y: top, width: superview.bounds.width + 80, height: tall))
    }

    private func scrolled() {
        guard let scroll else { return }
        let offset = scroll.contentView.bounds.minY + scroll.contentInsets.top
        // It is away before the page comes to its end.
        behind?.constant = -max(offset, 0) * (Motion.isOn ? 0.5 : 1)
        hero.backdrop.isInView = offset < HeroBackdrop.height
        let wanted = offset > max(hero.titleTop - 24, 40)
        guard wanted != isShown else { return }
        isShown = wanted
        back.show(wanted, animated: window != nil)
        page?.titleMoved()
    }

    /// The buttons of the hero once more, while those are out of sight.
    private lazy var all: [(item: NSToolbarItem, button: NSButton)] = hero.buttons.arrangedSubviews.compactMap { view in
        if let button = view as? PullButton { return (ToolMenu(button.name, button.symbolName, button.items), button) }
        // What is read opens beside its button, which has to be there for that.
        guard let button = view as? ActionButton, !button.name.isEmpty, button.name != "Info" else { return nil }
        return (ToolItem(button.name, button.symbolName) { [weak button] in button?.performClick(nil) }, button)
    }

    var tools: [[NSToolbarItem]] {
        let items = all.map(\.item)
        return [Array(items.prefix(2)), Array(items.dropFirst(2))].filter { !$0.isEmpty }
    }

    func isOut(_ id: NSToolbarItem.Identifier) -> Bool { all.contains { $0.item.itemIdentifier == id && (!isShown || $0.button.isHidden) } }
}
