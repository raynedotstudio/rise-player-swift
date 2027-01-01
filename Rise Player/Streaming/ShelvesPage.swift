import AppKit

/// A row of cards or songs under a title.
struct OnlineShelf {
    enum Style {
        /// Cards that scroll sideways, of this width.
        case cards(CGFloat)
        case round, wide
        /// Cards in rows, all of them in view.
        case grid
        /// Songs in columns of four.
        case songs
        /// Songs under each other.
        case list
    }

    var title: String?
    var subtitle: String?
    var style: Style
    var items: [GridItem]
    /// Opens the rest.
    var more: (() -> Void)?
    /// The places the items have in the whole list, when only some of it shows.
    var places: [Int]?

    /// Those of it that are looked for.
    @MainActor
    func sifted(_ wanted: Wanted) -> OnlineShelf {
        let found = items.indices.filter { wanted.fits(items[$0]) }
        var made = self
        (made.items, made.places, made.more) = (found.map { items[$0] }, found, nil)
        return made
    }

    @MainActor
    init(_ section: OnlineSection) {
        title = section.title
        subtitle = section.subtitle
        items = section.items.map { .online($0, in: section.items) }
        let isRound = !section.items.isEmpty && section.items.allSatisfy { $0.kind == .artist }
        style = switch section.layout {
        case "trackList": .songs
        case _ where isRound: .round
        case "grid": .grid
        default: .cards(["small": 130, "large": 230][section.cardSize] ?? 160)
        }
    }

    init(_ title: String?, _ style: Style, _ items: [GridItem], subtitle: String? = nil, more: (() -> Void)? = nil) {
        (self.title, self.subtitle, self.style, self.items, self.more) = (title, subtitle, style, items, more)
    }
}

/// A page of shelves under a header, for what the services have.
class ShelvesPage: PageViewController, Finds, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let grid = ShelfGrid()
    let scroll = NSScrollView()
    private(set) var shelves: [OnlineShelf] = []
    /// All there is, while only some of it shows.
    private var whole: [OnlineShelf] = []
    private var nothing: NSView?
    private var wanted = Wanted()
    private var before: CGFloat?
    var findsIn: String? { nil }
    private var empty: NSView?
    private var header = NSView()
    private var headerHeight: CGFloat = 0
    private var pending: CGFloat = 0
    private let wheel = NSProgressIndicator()
    private static let cell = NSUserInterfaceItemIdentifier("cell"), head = NSUserInterfaceItemIdentifier("head"), top = "page"

    /// A hero goes up to the window's edge.
    var topInset: CGFloat { pageHeader?.restingHeight ?? 56 }
    /// The title that stays at the top while the shelves go under it.
    private(set) var pageHeader: PageHeader?
    private var scrolling: Any?
    override var bottomInset: CGFloat { didSet { scroll.contentInsets.bottom = bottomInset } }

    override var offset: CGFloat {
        get { before ?? scroll.contentView.bounds.minY }
        set { pending = newValue }
    }

    func setHeader(_ header: PageHeader) { pageHeader = header }
    override var titleHeader: PageHeader? { pageHeader }

    func setHeader(_ view: NSView, height: CGFloat) {
        header = view
        headerHeight = height
    }

    /// The page's own controls stay where they are while its shelves are read.
    var isWorking = false {
        didSet {
            guard isWorking != oldValue else { return }
            isWorking ? wheel.startAnimation(nil) : wheel.stopAnimation(nil)
        }
    }

    override func loadView() {
        view = NSView()
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.delegate = self
        grid.collectionViewLayout = makeLayout()
        grid.register(OnlineCell.self, forItemWithIdentifier: Self.cell)
        for kind in [Self.top, NSCollectionView.elementKindSectionHeader] {
            grid.register(HeadView.self, forSupplementaryViewOfKind: kind, withIdentifier: Self.head)
        }
        scroll.documentView = grid
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 16, right: 0)
        wheel.style = .spinning
        wheel.controlSize = .regular
        wheel.isDisplayedWhenStopped = false
        view.add(scroll, wheel)
        activate(scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 wheel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor), wheel.topAnchor.constraint(equalTo: view.topAnchor, constant: topInset + headerHeight + 60))
        if isWorking { wheel.startAnimation(nil) }
        guard let pageHeader else { return }
        view.add(pageHeader)
        activate(pageHeader.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), pageHeader.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                 pageHeader.topAnchor.constraint(equalTo: view.topAnchor), pageHeader.heightAnchor.constraint(equalToConstant: 240))
        pageHeader.resized = { [weak self] in self?.inset() }
        pageHeader.titled = { [weak self] in self?.titleMoved() }
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.pageHeader?.scrolled(self.scroll.contentView.bounds.minY + self.scroll.contentInsets.top) } }
        }
    }

    /// What the sidebars cover of it. Its rows go on under them.
    private var sides = ScrollingPage.Sides()
    private var headerSides: [NSLayoutConstraint] = []

    override func viewDidLayout() {
        super.viewDidLayout()
        let safe = view.safeAreaInsets, now = ScrollingPage.Sides(left: safe.left, right: safe.right)
        guard now != sides else { return }
        sides = now
        scroll.scrollerInsets.right = now.right
        if headerSides.count == 2 {
            headerSides[0].constant = now.left
            headerSides[1].constant = -now.right
        }
        grid.collectionViewLayout?.invalidateLayout()
    }

    deinit { scrolling.map(NotificationCenter.default.removeObserver) }
    override func looksChanged() { pageHeader?.refresh() }

    func goToTop() {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Its buttons can take another row, or none.
    private func inset() {
        guard scroll.contentInsets.top != topInset else { return }
        let atTop = scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 1
        scroll.contentInsets.top = topInset
        guard atTop else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -topInset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func makeLayout() -> NSCollectionViewLayout {
        let configuration = NSCollectionViewCompositionalLayoutConfiguration()
        configuration.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(headerHeight, 1))), elementKind: Self.top, alignment: .top)]
        return NSCollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self, self.shelves.indices.contains(index) else { return Self.layout(OnlineShelf(nil, .list, []), 400) }
            let made = Self.layout(self.shelves[index], environment.container.effectiveContentSize.width - 48 - self.sides.left - self.sides.right)
            made.contentInsets.leading += self.sides.left
            made.contentInsets.trailing += self.sides.right
            return made
        }, configuration: configuration)
    }

    private static func layout(_ shelf: OnlineShelf, _ width: CGFloat) -> NSCollectionLayoutSection {
        func size(_ width: NSCollectionLayoutDimension, _ height: CGFloat) -> NSCollectionLayoutSize { .init(widthDimension: width, heightDimension: .absolute(height)) }
        let whole = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
        let section: NSCollectionLayoutSection
        func sideways(_ side: CGFloat, _ height: CGFloat) -> NSCollectionLayoutSection {
            let made = NSCollectionLayoutSection(group: .horizontal(layoutSize: size(.absolute(side), height), subitems: [whole]))
            made.orthogonalScrollingBehavior = .continuous
            made.interGroupSpacing = 18
            return made
        }
        switch shelf.style {
        case .cards(let side): section = sideways(side, side + 50)
        case .round: section = sideways(140, 190)
        case .wide: section = sideways(250, 250 * 9 / 16 + 50)
        case .songs:
            let row = NSCollectionLayoutItem(layoutSize: size(.fractionalWidth(1), 60))
            // A window that is narrow shows one column whole.
            let column = NSCollectionLayoutGroup.vertical(layoutSize: size(.absolute(min(340, width)), 60 * CGFloat(min(4, max(1, shelf.items.count)))), subitems: [row])
            section = NSCollectionLayoutSection(group: column)
            section.orthogonalScrollingBehavior = .continuousGroupLeadingBoundary
            section.interGroupSpacing = 12
        case .grid:
            let columns = max(1, Int((width + 18) / (156 + 18)))
            let side = (width - 18 * CGFloat(columns - 1)) / CGFloat(columns)
            let row = NSCollectionLayoutGroup.horizontal(layoutSize: size(.fractionalWidth(1), side + 50), subitem: whole, count: columns)
            row.interItemSpacing = .fixed(18)
            section = NSCollectionLayoutSection(group: row)
            section.interGroupSpacing = 16
        case .list:
            section = NSCollectionLayoutSection(group: .horizontal(layoutSize: size(.fractionalWidth(1), 52), subitems: [whole]))
        }
        section.contentInsets = .init(top: 8, leading: 24, bottom: 24, trailing: 24)
        if shelf.title?.isEmpty == false {
            section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: size(.fractionalWidth(1), shelf.subtitle?.isEmpty == false ? 48 : 34), elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top)]
        }
        return section
    }

    func show(_ shelves: [OnlineShelf], empty: @autoclosure () -> NSView?) {
        whole = shelves.filter { !$0.items.isEmpty }
        nothing = whole.isEmpty ? empty() : nil
        lay()
    }

    func find(_ text: String) {
        let new = Wanted(text)
        guard new != wanted else { return }
        let was = offset
        if wanted.isEmpty { before = was }
        wanted = new
        lay()
        if new.isEmpty { before = nil }
        grid.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: new.isEmpty ? was : min(scroll.contentView.bounds.minY, max(headerHeight - 120, 0) - scroll.contentInsets.top)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func lay() {
        let filled = wanted.isEmpty ? whole : whole.map { $0.sifted(wanted) }.filter { !$0.items.isEmpty }
        self.shelves = filled.isEmpty ? [OnlineShelf(nil, .list, [])] : filled
        empty?.removeFromSuperview()
        empty = nil
        grid.collectionViewLayout?.invalidateLayout()
        grid.reloadData()
        if filled.isEmpty {
            guard let made = nothing ?? (whole.isEmpty || wanted.isEmpty ? nil : noneFound()) else { return }
            empty = made
            view.add(made)
            activate(made.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), made.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                     made.topAnchor.constraint(equalTo: view.topAnchor, constant: topInset + headerHeight), made.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -60))
        } else if pending > 0 {
            let to = pending
            pending = 0
            grid.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: to))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { shelves.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { shelves[section].items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: Self.cell, for: path) as! OnlineCell
        let shelf = shelves[path.section]
        cell.show(shelf.items[path.item], shelf.style, number: (shelf.places?[path.item] ?? path.item) + 1)
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) { (item as? OnlineCell)?.card.wake() }
    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) { (item as? OnlineCell)?.card.rest() }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at path: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: Self.head, for: path)
        view.subviews.forEach { $0.removeFromSuperview() }
        if kind == Self.top {
            view.add(header)
            headerSides = [header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: sides.left), header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -sides.right)]
            activate(headerSides[0], headerSides[1], header.topAnchor.constraint(equalTo: view.topAnchor), header.bottomAnchor.constraint(equalTo: view.bottomAnchor))
            return view
        }
        let shelf = shelves[path.section]
        let title = label(shelf.title ?? "", 18, .semibold)
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
        let words = stack(.vertical, 1, [title])
        if let line = shelf.subtitle, !line.isEmpty { words.addArrangedSubview(label(line, 12, .regular, .secondaryLabelColor)) }
        view.add(words)
        activate(words.leadingAnchor.constraint(equalTo: view.leadingAnchor), words.centerYAnchor.constraint(equalTo: view.centerYAnchor))
        let section = path.section, ends = stack(.horizontal, 8, [ShelfArrows { [weak grid] in grid?.shelf(section) }])
        view.add(ends)
        activate(ends.trailingAnchor.constraint(equalTo: view.trailingAnchor), ends.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: ends.leadingAnchor, constant: -12))
        if let more = shelf.more {
            let button = ActionButton(title: "Show All", image: nil, handler: more)
            button.isBordered = false
            button.contentTintColor = .controlAccentColor
            button.setAccessibilityLabel("Show all of \(shelf.title ?? "these")")
            ends.insertArrangedSubview(button, at: 0)
        }
        return view
    }
}

/// A card, or a song of a list.
final class OnlineCell: NSCollectionViewItem {
    let card = Card()
    private let row = OnlineRow()

    override func loadView() {
        view = NSView()
        view.add(card, row)
        card.fill(view)
        row.fill(view)
    }

    func show(_ item: GridItem, _ style: OnlineShelf.Style, number: Int) {
        var isList = false
        switch style {
        case .list:
            isList = true
            row.show(item, number)
        case .songs: card.show(item, .row)
        case .round: card.show(item, .round)
        case .wide: card.show(item, .wide)
        default: card.show(item, .card)
        }
        card.isHidden = isList
        row.isHidden = !isList
    }
}

/// A song of an album or playlist: its number, title, artist and length. A double click plays the list from there.
final class OnlineRow: NSView {
    private let number = label("", 12, .regular, .tertiaryLabelColor)
    private let cover = CoverView()
    private let title = label("", 13, .medium)
    private let artist = label("", 12, .regular, .secondaryLabelColor)
    private let length = label("", 12, .regular, .secondaryLabelColor)
    private var coverWidth: NSLayoutConstraint!
    private var item: GridItem?
    private var isHovered = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        cover.pictureSize = .row
        number.alignment = .right
        number.font = Typeface.digits(12, .regular)
        length.font = Typeface.digits(12, .regular)
        length.alignment = .right
        length.setContentCompressionResistancePriority(.required, for: .horizontal)
        cover.corners = 5
        let words = stack(.vertical, 1, [title, artist])
        words.detachesHiddenViews = true
        add(number, cover, words, length)
        cover.heightAnchor.constraint(equalToConstant: 38).isActive = true
        coverWidth = cover.widthAnchor.constraint(equalToConstant: 38)
        coverWidth.isActive = true
        activate(number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), number.widthAnchor.constraint(equalToConstant: 26), number.centerYAnchor.constraint(equalTo: centerYAnchor),
                 cover.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 12), cover.centerYAnchor.constraint(equalTo: centerYAnchor),
                 words.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 12), words.centerYAnchor.constraint(equalTo: centerYAnchor),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: length.leadingAnchor, constant: -12),
                 length.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), length.centerYAnchor.constraint(equalTo: centerYAnchor))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ item: GridItem, _ place: Int) {
        self.item = item
        number.stringValue = String(place)
        // The length comes after a tab, as a card has no place for one.
        let parts = item.subtitle.components(separatedBy: "\t")
        title.stringValue = item.title
        artist.stringValue = parts.first ?? ""
        artist.isHidden = artist.stringValue.isEmpty
        length.stringValue = parts.count > 1 ? parts[1] : ""
        // The songs of an album would all have the cover that is above them.
        cover.isHidden = item.symbol.isEmpty && item.art == nil
        coverWidth.constant = cover.isHidden ? 0 : 38
        cover.symbol = item.symbol.isEmpty ? "music.note" : item.symbol
        cover.show(item.art)
        toolTip = item.title
        setAccessibilityLabel(([item.title] + parts).filter { !$0.isEmpty }.joined(separator: ", "))
        isHovered = false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isHovered else { return }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { item?.open() } }
    override func accessibilityPerformPress() -> Bool { item?.open(); return true }
    override func menu(for event: NSEvent) -> NSMenu? { item?.menu?() }
}
