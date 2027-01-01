import AppKit

struct GridItem {
    /// `tile` is a coloured one for a genre, and `top` the best result of a search with the songs beside it.
    enum Style { case card, round, wide, row, tile, top }
    var title: String
    var subtitle: String
    /// The file whose picture it has, or the address of one.
    var art: String?
    var picture: String?
    var symbol = "music.note"
    /// Up to four covers beside each other, for what has none of its own.
    var collage: [String] = []
    /// A second line under the first.
    var detail = ""
    /// Where it is, in the core's bits, for the logos of services.
    var source = 0
    /// What a menu for several at once is about, and what is dragged out.
    var entry: Entry?
    var files: [String] = []
    var open: () -> Void
    var play: (() -> Void)?
    var menu: (() -> NSMenu)?
    /// The artist whose logo it has for a title.
    var logo: String?
    /// Other words it is found by, such as the artist where that is not said.
    var words = ""
    /// Its page, for under Cover Flow.
    var page: Page?
    /// Of a tile, from one corner to the other.
    var colours: [NSColor] = []

    /// What tells it from the others on a page, however that is shown.
    var key: String { title + "\n" + (files.first ?? art ?? subtitle) }
}

struct GridSection {
    var title: String?
    var style: GridItem.Style
    var items: [GridItem]
    var size = CardSize.medium
    var isHorizontal = false
    var showsArt = true
    var showsTitle = true
    /// One row that goes sideways.
    var isStrip = false
    /// Rows that are words with a symbol, and need little room.
    var isCompact = false
    /// The logo before the title, for what is from a service.
    var logo: NSImage?
    /// A button beside the title.
    var action: (title: String, run: () -> Void)?

    /// Lines of words under or beside the pictures, as many as the fullest card has.
    fileprivate var lines: Int {
        (showsTitle ? 1 : 0) + (items.contains { !$0.subtitle.isEmpty } ? 1 : 0) + (items.contains { !$0.detail.isEmpty } ? 1 : 0)
    }
}

/// Cards in rows, which albums, artists, videos, playlists and search all use.
class GridPage: ScrollingPage, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewPrefetching {
    let grid = CardGrid()
    private(set) var sections: [GridSection] = []
    /// What the grid was last told of, which is not what the page has while covers are shown, or until the grid is read again. The system
    /// asks for a layout at any time, as when the header becomes smaller, and ends the app when its sections are not those it counted.
    private var laid: [GridSection] = []
    private var header = NSView()
    private var headerHeight: CGFloat = 0
    private(set) var flow: FlowView?
    private var made: Jumps?
    override var jumps: Jumps? { made }
    private static let cell = NSUserInterfaceItemIdentifier("cell")
    private static let head = NSUserInterfaceItemIdentifier("head")

    override var keepsSides: Bool { true }
    override func sidesChanged() {
        grid.collectionViewLayout?.invalidateLayout()
        for side in header.superview?.constraints ?? [] where side.firstItem === header {
            if side.firstAttribute == .leading { side.constant = sides.left }
            if side.firstAttribute == .trailing { side.constant = -sides.right }
        }
    }

    /// A header that scrolls with the cards, for pages that have no `PageHeader`.
    func setHeader(_ view: NSView, height: CGFloat) {
        header = view
        headerHeight = height
    }

    override func loadView() {
        super.loadView()
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.delegate = self
        grid.prefetchDataSource = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.chosen = { [weak self] in self?.selectedItems.compactMap(\.entry) ?? [] }
        grid.open = { [weak self] in self?.item(at: $0)?.open() }
        // Another layout would forget what is registered, so there is one, and it comes first.
        grid.collectionViewLayout = makeLayout()
        grid.register(CardItem.self, forItemWithIdentifier: Self.cell)
        grid.register(HeadView.self, forSupplementaryViewOfKind: "page", withIdentifier: Self.head)
        grid.register(HeadView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: Self.head)
        scroll.documentView = grid
    }

    private func item(at path: IndexPath) -> GridItem? {
        guard laid.indices.contains(path.section), laid[path.section].items.indices.contains(path.item) else { return nil }
        return laid[path.section].items[path.item]
    }

    // MARK: Layout

    private func makeLayout() -> NSCollectionViewLayout {
        let configuration = NSCollectionViewCompositionalLayoutConfiguration()
        if headerHeight > 0 {
            configuration.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(headerHeight)), elementKind: "page", alignment: .top)]
        }
        return NSCollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            // Never without one, which the system takes for a mistake that it can't go on after.
            guard let self, self.laid.indices.contains(index) else { return Self.layout(GridSection(title: nil, style: .row, items: []), 400) }
            let made = Self.layout(self.laid[index], environment.container.effectiveContentSize.width - 48 - self.sides.left - self.sides.right)
            made.contentInsets.leading += self.sides.left
            made.contentInsets.trailing += self.sides.right
            return made
        }, configuration: configuration)
    }

    private static func ideal(_ section: GridSection) -> CGFloat {
        let sizes: (CGFloat, CGFloat, CGFloat)
        switch (section.style, section.isHorizontal) {
        case (.row, _): return section.isCompact ? 200 : 320
        case (.tile, _): return 190
        case (.top, _): return 400
        case (.wide, true): sizes = (260, 320, 396)
        case (.wide, false): sizes = (184, 232, 300)
        case (_, true): sizes = (224, 278, 344)
        case (_, false): sizes = (128, 168, 224)
        }
        return section.size == .small ? sizes.0 : section.size == .large ? sizes.2 : sizes.1
    }

    /// How large the picture of a tile is that has its words beside it.
    static func side(_ size: CardSize) -> CGFloat { size == .small ? 56 : size == .large ? 104 : 80 }

    private static func layout(_ section: GridSection, _ width: CGFloat) -> NSCollectionLayoutSection {
        if section.style == .top { return topLayout(section, width) }
        let isTile = section.style == .row || section.isHorizontal
        let gap: CGFloat = isTile ? 10 : 18
        let ideal = ideal(section)
        let columns = max(1, Int((width + gap) / (ideal + gap)))
        let side = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let words = CGFloat(section.lines) * 18
        let height: CGFloat
        if section.style == .row {
            height = section.isCompact ? 36 : 60
        } else if section.style == .tile {
            height = 84
        } else if section.isHorizontal {
            height = section.showsArt ? Self.side(section.size) + 12 : max(words + 20, 44)
        } else {
            height = (section.showsArt ? section.style == .wide ? side * 9 / 16 : side : 0) + words + 14
        }
        let made: NSCollectionLayoutSection
        if section.isStrip {
            // As wide as in rows, so a strip and a page of the same cards look alike.
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .absolute(side), heightDimension: .absolute(max(height, 30))), subitems: [item])
            made = NSCollectionLayoutSection(group: group)
            made.orthogonalScrollingBehavior = .continuousGroupLeadingBoundary
            made.interGroupSpacing = gap
        } else {
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(max(height, 30))), subitem: item, count: columns)
            group.interItemSpacing = .fixed(gap)
            made = NSCollectionLayoutSection(group: group)
            made.interGroupSpacing = section.style == .tile ? 10 : isTile ? 6 : 14
        }
        return finished(made, section)
    }

    private static func finished(_ made: NSCollectionLayoutSection, _ section: GridSection) -> NSCollectionLayoutSection {
        made.contentInsets = .init(top: 8, leading: 24, bottom: 20, trailing: 24)
        if section.title != nil {
            made.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(34)),
                elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top)]
        }
        return made
    }

    /// The first item large, and the rest as rows beside it, or under it where there is no room.
    private static func topLayout(_ section: GridSection, _ width: CGFloat) -> NSCollectionLayoutSection {
        let rows = section.items.count - 1
        let isWide = width >= 700 && rows > 0
        let height: CGFloat = 252
        let top = NSCollectionLayoutItem(layoutSize: .init(widthDimension: isWide ? .fractionalWidth(0.4) : .fractionalWidth(1), heightDimension: .absolute(isWide ? height : 136)))
        guard rows > 0 else {
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .absolute(min(width, 480)), heightDimension: .absolute(136)), subitems: [top])
            return finished(NSCollectionLayoutSection(group: group), section)
        }
        let row = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(60)))
        let listHeight = CGFloat(rows) * 64 - 4
        let list = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: isWide ? .fractionalWidth(0.58) : .fractionalWidth(1), heightDimension: .absolute(listHeight)), subitems: Array(repeating: row, count: rows))
        list.interItemSpacing = .fixed(4)
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(isWide ? height : 136 + 8 + listHeight))
        let group = isWide ? NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [top, list]) : NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [top, list])
        group.interItemSpacing = isWide ? .flexible(8) : .fixed(8)
        return finished(NSCollectionLayoutSection(group: group), section)
    }

    // MARK: Showing

    func show(_ sections: [GridSection], jumps letters: [JumpLetter]? = nil, empty: @autoclosure () -> NSView) {
        let kept = selectedItems.compactMap(\.files.first)
        // A layout without a section does not show the page's header either.
        let filled = sections.filter { !$0.items.isEmpty }
        self.sections = filled.isEmpty ? [GridSection(title: nil, style: .row, items: [])] : filled
        made = letters.map { letters in
            Jumps(filled.map { RowGroup(title: $0.title ?? "", rows: []) }, letters) { [weak self] in self?.go(toSection: $0) }
        }
        let arrangement = arrangement
        let isFlow = arrangement?.layout == .flow && !filled.isEmpty
        let isSwitch = arrangement.map { last != nil && last! != ($0.layout, $0.size) } ?? false && view.window != nil && Motion.isOn
        let old = isSwitch ? seen() : [], mark = isSwitch ? mark() : nil
        last = arrangement.map { ($0.layout, $0.size) }
        pageHeader?.setFlow(isFlow, animated: isSwitch)
        showFlow(isFlow, filled, fading: isSwitch, from: mark)
        scroll.isHidden = isFlow
        pageHeader?.heading = nil
        if !isFlow {
            laid = self.sections
            grid.reloadData()
            grid.collectionViewLayout?.invalidateLayout()
        }
        settle(empty: filled.isEmpty ? empty() : nil, below: headerHeight)
        defer { if isSwitch { fly(from: old, mark) } }
        guard !isFlow, !kept.isEmpty else { return }
        let wanted = Set(kept)
        var paths: Set<IndexPath> = []
        for (section, own) in filled.enumerated() {
            for (item, one) in own.items.enumerated() where one.files.first.map(wanted.contains) == true { paths.insert(IndexPath(item: item, section: section)) }
        }
        grid.selectionIndexPaths = paths
    }

    // MARK: From one way to show it to another

    /// The way it is shown now.
    private var last: (layout: CardLayout, size: CardSize)?
    private let flights = CoverFlights()

    /// The cards that can be seen, in the order they have on the page.
    private var cards: [(path: IndexPath, card: Card, item: GridItem)] {
        grid.visibleItems().compactMap { one -> (IndexPath, Card, GridItem)? in
            guard let card = (one as? CardItem)?.card, let path = grid.indexPath(for: one), let item = item(at: path) else { return nil }
            return (path, card, item)
        }.sorted { $0.0 < $1.0 }
    }

    override func canZoom(_ steps: Int) -> Bool { arrangement?.canZoom(steps) ?? false }
    override func zoom(_ steps: Int) -> Bool { arrangement?.zoom(steps) ?? false }

    private func seen() -> [CoverFlights.Seen] {
        if let flow { return flow.covers.seen() }
        return scroll.isHidden ? [] : cards.compactMap { flights.seen($0.card.cover, $0.item.key) }
    }

    /// What the listener is looking at, to have it in sight the other way too, and how far down the page it is. At the top that is the top.
    private func mark() -> (key: String, top: CGFloat?)? {
        if let flow { return flow.covers.item.map { ($0.key, nil) } }
        if pinchPoint == nil, let chosen = selectedItems.first { return (chosen.key, nil) }
        guard offset > 40 else { return nil }
        if let point = pinchPoint, let path = grid.indexPathForItem(at: grid.convert(point, from: nil)), let item = item(at: path), let frame = grid.layoutAttributesForItem(at: path)?.frame {
            return (item.key, frame.minY - scroll.contentView.bounds.minY)
        }
        let top = scroll.contentView.bounds.minY + (pageHeader?.shownHeight ?? 56)
        for one in cards {
            if let frame = grid.layoutAttributesForItem(at: one.path)?.frame, frame.minY >= top - frame.height / 2 { return (one.item.key, max(frame.minY - scroll.contentView.bounds.minY, 0)) }
        }
        return nil
    }

    private func place(of key: String) -> IndexPath? {
        for (section, own) in sections.enumerated() { if let item = own.items.firstIndex(where: { $0.key == key }) { return IndexPath(item: item, section: section) } }
        return nil
    }

    private func fly(from old: [CoverFlights.Seen], _ mark: (key: String, top: CGFloat?)?) {
        if let flow {
            flights.clear()
            view.layoutSubtreeIfNeeded()
            return flow.arrive(from: old)
        }
        view.layoutSubtreeIfNeeded()
        if let mark, let path = place(of: mark.key), let frame = grid.layoutAttributesForItem(at: path)?.frame {
            let bounds = scroll.contentView.bounds, top = pageHeader?.shownHeight ?? 56
            if let wanted = mark.top {
                goTo(min(max(frame.minY - wanted + scroll.contentInsets.top, 0), lowest))
            } else if frame.minY < bounds.minY + top || frame.maxY > bounds.maxY - bottomInset {
                goTo(max(frame.midY - (bounds.height + top - bottomInset) / 2 + scroll.contentInsets.top, 0))
            }
            view.layoutSubtreeIfNeeded()
        }
        let cards = cards
        cards.forEach { $0.card.layoutSubtreeIfNeeded() }
        let known = Set(old.map(\.key))
        flights.fly(old, to: cards.map { ($0.item.key, $0.card.cover) }, over: scroll, in: view, offset: scroll.contentView.bounds.minY)
        for (place, one) in cards.enumerated() { one.card.comeIn(after: Flight.delay(place), withCover: !known.contains(one.item.key)) }
    }

    private func showFlow(_ wanted: Bool, _ sections: [GridSection], fading: Bool, from mark: (key: String, top: CGFloat?)?) {
        guard wanted, let arrangement else {
            flow?.leave(fading: fading)
            flow = nil
            return
        }
        let isNew = flow == nil, flow = flow ?? {
            let made = FlowView(owner: self)
            view.addSubview(made, positioned: .above, relativeTo: scroll)
            made.translatesAutoresizingMaskIntoConstraints = false
            activate(made.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), made.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                     made.topAnchor.constraint(equalTo: view.topAnchor, constant: 58), made.bottomAnchor.constraint(equalTo: view.bottomAnchor))
            self.flow = made
            DispatchQueue.main.async { [weak made] in
                made?.takeFocus()
                if !fading { made.map { Motion.appear($0, seconds: 0.25) } }
            }
            return made
        }()
        flow.bottomInset = bottomInset
        flow.show(sections, arrangement)
        if isNew, let mark, let place = sections.flatMap(\.items).firstIndex(where: { $0.key == mark.key }) { flow.covers.begin(at: place) }
    }

    override var bottomInset: CGFloat { didSet { flow?.bottomInset = bottomInset } }

    override func looksChanged() {
        super.looksChanged()
        reload()
    }

    private func go(toSection index: Int) {
        guard sections.indices.contains(index) else { return }
        if let flow { return flow.go(toGroup: index) }
        let path = IndexPath(item: 0, section: index)
        guard let frame = grid.collectionViewLayout?.layoutAttributesForSupplementaryView(ofKind: NSCollectionView.elementKindSectionHeader, at: path)?.frame else { return }
        goTo(frame.minY + scroll.contentInsets.top - (pageHeader.map { $0.shownHeight } ?? 56) + 4)
        // What it goes to may be long, and its header is only small once it is there.
        DispatchQueue.main.async { [self] in goTo(frame.minY + scroll.contentInsets.top - (pageHeader.map { $0.shownHeight } ?? 56) + 4) }
    }

    /// The heading of the cards at the top stays in sight.
    override func didScroll() {
        super.didScroll()
        flights.scrolled(scroll.contentView.bounds.minY)
        guard let pageHeader, let made, laid.count > 1 || laid.first?.title != nil, pageHeader.isScrolled else {
            pageHeader?.heading = nil
            return
        }
        let top = scroll.contentView.bounds.minY + pageHeader.shownHeight
        var low = 0, high = laid.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            let frame = grid.collectionViewLayout?.layoutAttributesForSupplementaryView(ofKind: NSCollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: middle))?.frame
            if (frame?.minY ?? 0) <= top { low = middle } else { high = middle - 1 }
        }
        pageHeader.heading = laid[low].title
        pageHeader.openHeading = { made.open(from: $0, $0.bounds) }
    }

    // MARK: The cards

    var selectedItems: [GridItem] { grid.selectionIndexPaths.sorted().compactMap(item) }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { laid.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { laid[section].items.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.cell, for: indexPath) as! CardItem
        var section = laid[indexPath.section]
        if section.style == .top, indexPath.item > 0 { section.style = .row }
        item.card.show(section.items[indexPath.item], section)
        item.card.menuFor = { [weak self, weak item] in self?.menu(for: item) }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) { (item as? CardItem)?.card.wake() }
    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) { (item as? CardItem)?.card.rest() }

    /// The covers of those that come next are read before they are in sight.
    func collectionView(_ collectionView: NSCollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        Artwork.shared.prepare(indexPaths.compactMap { path in
            guard let item = item(at: path), laid[path.section].showsArt, item.picture == nil, item.collage.isEmpty, let art = item.art else { return nil }
            return (art, laid[path.section].style == .row ? .row : .card)
        })
    }

    /// A menu is about everything that is chosen when it is opened on a part of it.
    private func menu(for card: CardItem?) -> NSMenu? {
        guard let card, let path = grid.indexPath(for: card), let one = item(at: path) else { return nil }
        let chosen = selectedItems.compactMap(\.entry)
        guard grid.selectionIndexPaths.contains(path), chosen.count > 1 else { return one.menu?() }
        return Actions.menu(chosen, play: { Actions.play(chosen) })
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: Self.head, for: indexPath)
        view.subviews.forEach { $0.removeFromSuperview() }
        if kind == "page" {
            view.add(header)
            activate(header.topAnchor.constraint(equalTo: view.topAnchor), header.bottomAnchor.constraint(equalTo: view.bottomAnchor), header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: sides.left),
                     header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -sides.right))
        } else {
            let title = laid[indexPath.section].title ?? ""
            let words: NSView = made.map { jumps in GroupHeading(title) { jumps.open(from: $0, $0.bounds) } } ?? (laid[indexPath.section].logo.map { logo in
                let picture = NSImageView(image: logo)
                picture.setAccessibilityElement(false)
                return stack(.horizontal, 7, [picture, label(title, 18, .semibold)])
            } ?? label(title, 18, .semibold))
            view.add(words)
            activate(words.leadingAnchor.constraint(equalTo: view.leadingAnchor), words.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                     words.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor))
            if let action = laid[indexPath.section].action {
                let button = ActionButton(title: action.title, image: nil, handler: action.run)
                button.isBordered = false
                button.contentTintColor = .controlAccentColor
                button.setAccessibilityLabel("\(action.title), \(title)")
                view.add(button)
                activate(button.leadingAnchor.constraint(equalTo: words.trailingAnchor, constant: 12), button.centerYAnchor.constraint(equalTo: words.centerYAnchor, constant: 1),
                         button.heightAnchor.constraint(greaterThanOrEqualToConstant: 24))
            }
            if laid[indexPath.section].isStrip {
                let section = indexPath.section, arrows = ShelfArrows { [weak grid] in grid?.shelf(section) }
                view.add(arrows)
                activate(arrows.trailingAnchor.constraint(equalTo: view.trailingAnchor), arrows.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                         words.trailingAnchor.constraint(lessThanOrEqualTo: arrows.leadingAnchor, constant: -12))
            }
        }
        return view
    }
}

/// The heading of a group. A click shows the others, to go to.
final class GroupHeading: NSButton {
    override var toolTip: String? { didSet { Tips.watch(self) } }

    private var pressedIt: (NSView) -> Void = { _ in }

    convenience init(_ words: String, points: CGFloat = 18, _ pressed: @escaping (NSView) -> Void) {
        self.init(frame: .zero)
        pressedIt = pressed
        isBordered = false
        set(words, points)
        toolTip = "Go to another group"
        target = self
        action = #selector(press)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        lineBreakMode = .byTruncatingTail
    }

    func set(_ words: String, _ points: CGFloat) {
        attributedTitle = NSAttributedString(string: words, attributes: [.font: Typeface.font(points, .semibold), .foregroundColor: NSColor.labelColor])
        setAccessibilityLabel(words)
    }

    @objc private func press() { pressedIt(self) }
}

final class HeadView: NSView, NSCollectionViewElement {}

/// Arrow keys choose a card, and Return opens it.
final class CardGrid: ShelfGrid, NSMenuItemValidation {
    var open: (IndexPath) -> Void = { _ in }
    /// What is chosen, for the clipboard.
    var chosen: () -> [Entry] = { [] }

    @objc func copy(_ sender: Any?) { Actions.copy(chosen()) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(copy(_:)) || !chosen().isEmpty }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: if let first = selectionIndexPaths.min() { open(first) }
        case 53 where !selectionIndexPaths.isEmpty: selectionIndexPaths = []
        default: super.keyDown(with: event)
        }
    }

    /// Nothing is chosen at first, so the first arrow key has a card to begin at.
    override func moveDown(_ sender: Any?) { if begins() { super.moveDown(sender) } }
    override func moveRight(_ sender: Any?) { if begins() { super.moveRight(sender) } }

    private func begins() -> Bool {
        guard selectionIndexPaths.isEmpty, numberOfSections > 0, numberOfItems(inSection: 0) > 0 else { return true }
        let first = indexPathsForVisibleItems().min() ?? IndexPath(item: 0, section: 0)
        selectionIndexPaths = [first]
        return false
    }
}

final class CardItem: NSCollectionViewItem {
    let card = Card()
    override func loadView() { view = card }
    override var isSelected: Bool { didSet { card.isChosen = isSelected } }

    override func viewDidLoad() {
        super.viewDidLoad()
        card.choose = { [weak self] in self?.choose() }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        card.isChosen = false
        card.rest()
    }

    private func choose() {
        guard let grid = collectionView, let path = grid.indexPath(for: self) else { return }
        if grid.selectionIndexPaths.remove(path) == nil { grid.selectionIndexPaths.insert(path) }
        grid.window?.makeFirstResponder(grid)
    }
}

/// A picture with words under it, or beside it in a row.
final class Card: NSView, NSDraggingSource {
    let cover = CoverView()
    private let title = label("", 13, .medium)
    private let subtitle = label("", 12, .regular, .secondaryLabelColor)
    private let detail = label("", 12, .regular, .secondaryLabelColor)
    /// Only while the pointer is over it, as glass takes more memory than all the rest of a card.
    private var playGlass: GlassView?
    private let logos = ServiceLogos()
    private let written = NSImageView()
    private var writing: Task<Void, Never>?
    private var gradient: CAGradientLayer?
    private var item: GridItem?
    private var section = GridSection(title: nil, style: .card, items: [])
    private var pressed: NSPoint?
    private var hovered = false { didSet { showHover(softly: true) } }
    var isChosen = false { didSet { if isChosen != oldValue { showHover() } } }
    var choose: (() -> Void)?
    var menuFor: (() -> NSMenu?)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        written.isHidden = true
        written.imageScaling = .scaleProportionallyUpOrDown
        written.setAccessibilityElement(false)
        for view in [cover, title, written, subtitle, detail, logos] { addSubview(view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func rest() {
        isResting = true
        cover.rest()
        writing?.cancel()
        written.image = nil
    }

    private var isResting = false
    /// Shows again what it had, for one that comes back into view as it is.
    func wake() { if isResting, let item { show(item, section) } }

    /// What it stands for.
    var name: String { item?.title ?? "" }

    /// After the page has been shown another way: the words fade in, and the cover with them unless it flies here.
    func comeIn(after delay: Double, withCover: Bool) {
        if withCover { return CoverFlights.appear(self, after: delay + 0.04) }
        for words in [title, subtitle, detail, written, logos] as [NSView] { CoverFlights.appear(words, after: delay + 0.12) }
    }

    func show(_ item: GridItem, _ style: GridItem.Style) { show(item, GridSection(title: nil, style: style, items: [item])) }

    func show(_ item: GridItem, _ section: GridSection) {
        self.item = item
        self.section = section
        isResting = false
        for view in [self, cover, title, subtitle, detail, written, logos] as [NSView] { CoverFlights.rest(view) }
        title.stringValue = item.title
        subtitle.stringValue = item.subtitle
        detail.stringValue = item.detail
        title.isHidden = !section.showsTitle
        subtitle.isHidden = item.subtitle.isEmpty
        detail.isHidden = item.detail.isEmpty
        cover.isHidden = !section.showsArt
        cover.isRound = (section.style == .round || section.style == .top && item.entry?.isPerson == true) && Settings.shared.string("Look.ArtistShape") == "Round"
        cover.symbol = item.symbol
        let isCentred = section.style == .round && !section.isHorizontal
        for words in [title, subtitle, detail] { words.alignment = isCentred ? .center : .left }
        cover.pictureSize = section.style == .row ? .row : .card
        cover.show(item)
        logos.show(item.source)
        writeLogo()
        let isTop = section.style == .top
        title.font = Typeface.font(isTop ? 20 : section.style == .tile ? 15 : 13, isTop || section.style == .tile ? .bold : .medium)
        title.textColor = section.style == .tile ? .white : .labelColor
        subtitle.textColor = section.style == .tile ? .white.withAlphaComponent(0.85) : .secondaryLabelColor
        paint(section.style == .tile ? item.colours : [])
        toolTip = item.title
        setAccessibilityLabel([item.title, item.subtitle, item.detail].filter { !$0.isEmpty }.joined(separator: ", "))
        hovered = false
        needsLayout = true
    }

    /// The name as the artist writes it stands in for the title, once it is there.
    private func writeLogo() {
        writing?.cancel()
        written.isHidden = true
        title.alphaValue = 1
        guard let name = item?.logo, section.showsTitle else { return }
        let onLight = !Theme.isDark(self)
        writing = Task { [weak self] in
            // Those that are only scrolled past are not worth a download.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let image = await ServiceInfo.logo(artist: name, onLight: onLight, isList: true), !Task.isCancelled, let self else { return }
            written.image = image
            written.imageAlignment = title.alignment == .center ? .alignCenter : .alignLeft
            written.isHidden = false
            title.alphaValue = 0
            needsLayout = true
        }
    }

    private var isTile: Bool { section.style == .row || section.style == .top || section.isHorizontal }

    private func paint(_ colours: [NSColor]) {
        guard !colours.isEmpty else {
            gradient?.removeFromSuperlayer()
            gradient = nil
            return
        }
        let fade = gradient ?? CAGradientLayer()
        fade.colors = colours.map(\.cgColor)
        fade.startPoint = CGPoint(x: 0, y: 0)
        fade.endPoint = CGPoint(x: 1, y: 1)
        fade.cornerRadius = 10
        fade.cornerCurve = .continuous
        if gradient == nil { layer?.insertSublayer(fade, at: 0) }
        gradient = fade
    }

    override var toolTip: String? { didSet { Tips.watch(self) } }

    override func layout() {
        super.layout()
        if section.style == .tile {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient?.frame = bounds
            CATransaction.commit()
            cover.frame = NSRect(x: bounds.width - 62, y: bounds.height - 62, width: 52, height: 52)
            title.frame = NSRect(x: 12, y: 10, width: bounds.width - 24, height: 20)
            subtitle.frame = NSRect(x: 12, y: 31, width: bounds.width - 84, height: 16)
            layer?.cornerRadius = 10
            return
        }
        let lines = [title, subtitle, detail].filter { !$0.isHidden }
        if isTile {
            let isTop = section.style == .top
            let side = isTop ? min(bounds.height - 24, 150) : section.style == .row ? (section.isCompact ? 24 : 48) : GridPage.side(section.size)
            let wide = section.style == .wide
            let width = !section.showsArt ? 0 : wide ? side * 16 / 9 : side
            let left: CGFloat = isTop ? 14 : 6
            cover.frame = NSRect(x: left, y: (bounds.height - side) / 2, width: width, height: side)
            let x: CGFloat = width > 0 ? left + width + (isTop ? 18 : 12) : 12
            var y = (bounds.height - CGFloat(lines.count) * 18 - (isTop ? 8 : 0)) / 2
            for words in lines {
                let height: CGFloat = isTop && words === title ? 25 : 17
                words.frame = NSRect(x: x, y: y, width: bounds.width - x - 10, height: height)
                y += height + 1
            }
            playGlass?.frame = NSRect(x: bounds.width - 46, y: isTop ? bounds.height - 48 : (bounds.height - 38) / 2, width: 38, height: 38)
            logos.frame = NSRect(x: left + width - logos.width - 3, y: cover.frame.maxY - 19, width: logos.width, height: 16)
        } else {
            let art = section.style == .wide ? bounds.width * 9 / 16 : bounds.width
            cover.frame = NSRect(x: 0, y: 0, width: bounds.width, height: section.showsArt ? min(art, bounds.height) : 0)
            var y = cover.frame.height + 7
            for words in lines {
                words.frame = NSRect(x: 0, y: y, width: bounds.width, height: 17)
                y += 18
            }
            playGlass?.frame = NSRect(x: bounds.width - 46, y: max(cover.frame.height - 46, 0), width: 38, height: 38)
            logos.frame = NSRect(x: 8, y: max(cover.frame.height - 24, 0), width: logos.width, height: 16)
        }
        written.frame = title.frame.insetBy(dx: 0, dy: -1)
        layer?.cornerRadius = isTile ? 10 : max(Theme.coverCorners(bounds.width), 6)
    }

    override func viewDidChangeEffectiveAppearance() {
        showHover()
        if item?.logo != nil { writeLogo() }
    }

    private func showHover(softly: Bool = false) {
        let plays = hovered && item?.play != nil
        showPlay(plays, softly)
        let old = layer?.backgroundColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill: NSColor? = isChosen ? .controlAccentColor.withAlphaComponent(0.28) : hovered && isTile ? .labelColor.withAlphaComponent(0.07)
                : section.style == .top ? .labelColor.withAlphaComponent(0.045) : nil
            layer?.backgroundColor = fill?.cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
        if softly, Motion.isOn, old != layer?.backgroundColor {
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = old ?? NSColor.clear.cgColor
            fade.duration = 0.15
            layer?.add(fade, forKey: "hover")
        }
        layer?.borderWidth = isChosen ? 2 : 0
        setAccessibilitySelected(isChosen)
    }

    private func showPlay(_ isIt: Bool, _ softly: Bool) {
        if isIt, playGlass == nil {
            let play = IconButton("play.fill", "Play", side: 38, points: 15) {}, glass = GlassView()
            play.target = self
            play.action = #selector(playPressed)
            glass.cornerRadius = 19
            glass.show(play)
            glass.isHidden = true
            addSubview(glass)
            playGlass = glass
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        guard let glass = playGlass else { return }
        guard softly else {
            glass.isHidden = !isIt
            if !isIt { dropPlay() }
            return
        }
        Motion.show(glass, isIt)
        if !isIt { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in if let self, !(hovered && item?.play != nil) { dropPlay() } } }
    }

    private func dropPlay() {
        playGlass?.removeFromSuperview()
        playGlass = nil
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseDown(with event: NSEvent) {
        pressed = event.locationInWindow
        Motion.run(0.08, { animator().alphaValue = 0.75 })
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = pressed, hypot(event.locationInWindow.x - from.x, event.locationInWindow.y - from.y) > 5, let item, !item.files.isEmpty else { return }
        pressed = nil
        alphaValue = 1
        let picture = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { [cover] rect in
            cover.image?.draw(in: rect)
            return true
        }
        let dragged = item.files.filter { !$0.contains("://") }.map { path -> NSDraggingItem in
            let one = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
            one.setDraggingFrame(NSRect(origin: convert(event.locationInWindow, from: nil), size: picture.size), contents: picture)
            return one
        }
        if !dragged.isEmpty { beginDraggingSession(with: dragged, event: event, source: self) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    override func mouseUp(with event: NSEvent) {
        Motion.run(0.15, { animator().alphaValue = 1 })
        guard pressed != nil else { return }
        pressed = nil
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift), let choose { return choose() }
        CardFlight.leave(cover.isHidden ? nil : cover.image, cover.convert(cover.bounds, to: nil), corners: cover.isRound ? cover.bounds.width / 2 : Theme.coverCorners(cover.bounds.width))
        item?.open()
    }

    override func accessibilityPerformPress() -> Bool { item?.open(); return true }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = menuFor?() ?? item?.menu?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height), in: self)
        return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuFor?() ?? item?.menu?() }
    @objc private func playPressed() { item?.play?() }
}

/// The logos of the services something is on.
final class ServiceLogos: NSView {
    private static let pictures: [(Int, String, NSImage?)] = Service.allCases.map { ($0.place, $0.name, ServiceLogo.image($0.rawValue)) }
    private var views: [NSImageView] = []
    var width: CGFloat { Self.width(views.count) }
    static func width(_ count: Int) -> CGFloat { CGFloat(count) * 19 }

    /// The most that any of these has.
    static func most(_ sources: some Sequence<Int>) -> Int {
        guard Settings.shared.bool("Look.ServiceLogos") else { return 0 }
        let places = pictures.filter { $0.2 != nil }.map(\.0)
        var most = 0
        for source in Set(sources) { most = max(most, places.reduce(0) { $0 + (source & $1 != 0 ? 1 : 0) }) }
        return most
    }

    func show(_ source: Int) {
        let wanted = source & 6 != 0 && Settings.shared.bool("Look.ServiceLogos") ? Self.pictures.filter { source & $0.0 != 0 && $0.2 != nil } : []
        guard wanted.count != views.count || !wanted.isEmpty else { return }
        views.forEach { $0.removeFromSuperview() }
        views = wanted.enumerated().map { place, logo in
            let view = NSImageView(frame: NSRect(x: CGFloat(place) * 19, y: 0, width: 16, height: 16))
            view.image = logo.2
            view.imageScaling = .scaleProportionallyUpOrDown
            view.toolTip = logo.1
            view.setAccessibilityLabel(logo.1)
            addSubview(view)
            return view
        }
    }
}
