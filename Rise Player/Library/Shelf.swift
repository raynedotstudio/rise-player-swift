import AppKit

/// Cards that scroll sideways under a title. Only those in view are made.
final class Shelf: NSView, NSCollectionViewDataSource {
    enum Style { case card, round, wide, songs }
    private static let cell = NSUserInterfaceItemIdentifier("cell")
    let title: String
    private(set) var height: CGFloat
    private let style: Style
    /// All there are, those that are here while nothing is looked for, and those that show now.
    private let all: [GridItem], usual: [GridItem]
    private var items: [GridItem]
    private var scrollHeight: NSLayoutConstraint?
    private var showAll: NSButton?
    var isEmpty: Bool { usual.isEmpty }
    private let grid = NSCollectionView()
    private let scroll = ShelfScroll()

    /// How high one is. Without cards it is a title with its buttons.
    static func height(_ style: Style, _ count: Int) -> CGFloat {
        guard count > 0 else { return 52 }
        return 52 + size(style).height * (style == .songs ? CGFloat(min(count, 4)) : 1) + 10
    }

    private static func size(_ style: Style) -> NSSize {
        switch style {
        case .card, .round: NSSize(width: 150, height: 200)
        case .wide: NSSize(width: 250, height: 191)
        case .songs: NSSize(width: 320, height: 56)
        }
    }

    init(_ title: String, _ items: [GridItem], _ style: Style = .card, of all: [GridItem]? = nil, beside: [NSView] = [], more: (() -> Void)? = nil) {
        self.title = title
        self.style = style
        self.items = items
        usual = items
        self.all = all ?? items
        height = Self.height(style, items.count)
        super.init(frame: .zero)
        let words = label(title, 18, .semibold)
        words.setAccessibilityRole(.init(rawValue: "AXHeading"))
        words.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        let start = stack(.horizontal, 14, [words] + beside), end = stack(.horizontal, 8, [])
        if let more {
            let button = ActionButton(title: "Show All", image: nil, handler: more)
            button.isBordered = false
            button.contentTintColor = .controlAccentColor
            button.setAccessibilityLabel("Show all of \(title)")
            end.addArrangedSubview(button)
            showAll = button
        }
        add(start, end)
        activate(start.centerYAnchor.constraint(equalTo: topAnchor, constant: 29), start.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
                 end.centerYAnchor.constraint(equalTo: start.centerYAnchor), end.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
                 start.trailingAnchor.constraint(lessThanOrEqualTo: end.leadingAnchor, constant: -12))
        guard !items.isEmpty else { return }
        if items.count > 1 { end.addArrangedSubview(ShelfArrows { [weak scroll] in scroll }) }

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = Self.size(style)
        layout.minimumLineSpacing = style == .songs ? 8 : 18
        layout.minimumInteritemSpacing = 0
        layout.sectionInset = NSEdgeInsets(top: 0, left: style == .songs ? 22 : 28, bottom: 0, right: 28)
        grid.collectionViewLayout = layout
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.register(CardItem.self, forItemWithIdentifier: Self.cell)
        grid.setAccessibilityLabel(title)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        // The layout complains about a height that is not there yet.
        scroll.frame = NSRect(x: 0, y: 0, width: 800, height: height - 62)
        grid.frame = scroll.bounds
        scroll.documentView = grid
        add(scroll)
        sides = [scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor)]
        activate(scroll.topAnchor.constraint(equalTo: topAnchor, constant: 52), sides[0], sides[1])
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: height - 62)
        scrollHeight?.isActive = true
    }

    /// Those that are made, which is those in view.
    var cards: [Card] {
        grid.layoutSubtreeIfNeeded()
        return grid.visibleItems().compactMap { ($0 as? CardItem)?.card }
    }

    /// Shows only what is looked for, also of what there was no room for, and says whether there is any.
    func sift(_ wanted: Wanted) -> Bool {
        items = wanted.isEmpty ? usual : all.filter(wanted.fits)
        showAll?.isHidden = !wanted.isEmpty
        height = Self.height(style, items.count)
        guard let scrollHeight else { return false }
        scrollHeight.constant = max(height - 62, 0)
        grid.reloadData()
        scroll.contentView.scroll(to: .zero)
        return !items.isEmpty
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The place it is scrolled to, for one that takes over from another.
    var along: CGFloat {
        get { pending ?? scroll.contentView.bounds.minX }
        set {
            pending = newValue > 0 ? newValue : nil
            needsLayout = true
        }
    }
    private var pending: CGFloat?

    private var sides: [NSLayoutConstraint] = []

    /// One that is as wide as its page goes on under the sidebars beside that.
    private func reach() {
        guard sides.count == 2, let insets = enclosingScrollView?.contentInsets, let table = enclosingScrollView?.documentView, !(superview is Highlights) else { return }
        let whole = abs(table.bounds.width - bounds.width) < 1, left = whole ? insets.left : 0, right = whole ? insets.right : 0
        guard sides[0].constant != -left || sides[1].constant != right else { return }
        sides[0].constant = -left
        sides[1].constant = right
        let was = scroll.contentInsets.left
        scroll.contentInsets = NSEdgeInsets(top: 0, left: left, bottom: 0, right: right)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX + was - left, y: 0))
    }

    override func layout() {
        reach()
        super.layout()
        guard let to = pending, window != nil, bounds.width > 0, !items.isEmpty else { return }
        // It has no length to scroll along until the cards are placed.
        DispatchQueue.main.async { [self] in
            guard pending != nil else { return }
            pending = nil
            scroll.layoutSubtreeIfNeeded()
            let most = max((grid.collectionViewLayout?.collectionViewContentSize.width ?? 0) - scroll.contentView.bounds.width, 0)
            scroll.contentView.scroll(to: NSPoint(x: min(to, most), y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.cell, for: path) as! CardItem
        item.card.show(items[path.item], [.card: .card, .round: .round, .wide: .wide, .songs: .row][style]!)
        return item
    }

    /// Lets the page scroll when the wheel turns up or down over it.
    private final class ShelfScroll: NSScrollView {
        /// The collection asks for one, which would cover the words under the cards.
        override var hasHorizontalScroller: Bool {
            get { false }
            set { super.hasHorizontalScroller = false }
        }

        override func scrollWheel(with event: NSEvent) {
            if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
        }
    }
}

/// Two shelves on one line, the first only as wide as its one card.
final class Highlights: NSView {
    let height: CGFloat
    let first: Shelf, second: Shelf

    init(_ first: Shelf, _ second: Shelf) {
        height = max(first.height, second.height)
        (self.first, self.second) = (first, second)
        super.init(frame: .zero)
        add(first, second)
        activate(first.topAnchor.constraint(equalTo: topAnchor), first.leadingAnchor.constraint(equalTo: leadingAnchor), first.widthAnchor.constraint(equalToConstant: 206),
                 first.heightAnchor.constraint(equalToConstant: first.height), second.topAnchor.constraint(equalTo: topAnchor), second.heightAnchor.constraint(equalToConstant: second.height),
                 second.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: -10), second.trailingAnchor.constraint(equalTo: trailingAnchor))
    }

    required init?(coder: NSCoder) { fatalError() }
}
