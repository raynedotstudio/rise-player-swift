import AppKit

/// The title of a page, large above what is on it, which goes up with that. Then the window says it, in its toolbar, where everything that can
/// be done with the page is. What is to stay in sight below the toolbar does.
final class PageHeader: NSView {
    private let back = SoftEdge()
    private let picture = NSImageView()
    private let title: NSTextField
    private let page: String
    private let symbolName: String
    private weak var arrangement: Arrangement?
    /// Groups of items for the toolbar.
    var tools: [[NSToolbarItem]]
    /// Other things between the title and the page, such as the kinds of results of a search.
    var extra: NSView? {
        didSet {
            guard extra !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let extra { addSubview(extra) }
            needsLayout = true
            resized()
        }
    }
    /// The group that is at the top of the page, under the toolbar while it is scrolled.
    var heading: String? {
        didSet {
            guard heading != oldValue else { return }
            groupHeading.isHidden = heading == nil
            if let heading { groupHeading.set(heading, 14) }
            if (heading == nil) != (oldValue == nil) { arrange() }
        }
    }
    var openHeading: (NSView) -> Void = { _ in }
    private lazy var groupHeading: GroupHeading = {
        let made = GroupHeading("", points: 14) { [weak self] in self?.openHeading($0) }
        made.alignment = .left
        made.isHidden = true
        addSubview(made)
        return made
    }()

    /// Told when it needs another height at rest.
    var resized: () -> Void = {}
    /// Told when the window is to say the title, or need not any more.
    var titled: () -> Void = {}
    /// Cover Flow has no room to spare, so the window has the title always.
    private(set) var isFlow = false

    func setFlow(_ isIt: Bool, animated: Bool) {
        guard isIt != isFlow else { return }
        isFlow = isIt
        arrange()
        resized()
        titled()
    }

    /// The title has gone under the toolbar.
    private(set) var isScrolled = false
    private var offset: CGFloat = 0
    var isTitleAway: Bool { isScrolled || isFlow }
    private static let top: CGFloat = 52
    private static let side: CGFloat = 24

    init(_ words: String, page: String = "", symbol: String = "", tools: [[NSToolbarItem]] = [], arrangement: Arrangement? = nil) {
        title = label(words, 30, .bold)
        self.page = page
        symbolName = symbol
        self.arrangement = arrangement
        self.tools = tools + (arrangement?.tools() ?? [])
        super.init(frame: .zero)
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
        for view in [picture, title] { addSubview(view) }
        showIcon()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var text: String {
        get { title.stringValue }
        set {
            guard newValue != title.stringValue else { return }
            title.stringValue = newValue
            needsLayout = true
            titled()
        }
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

    /// What it or its tools say may have changed.
    func refresh() {
        showIcon()
        arrangement?.refreshTools()
        arrange()
        resized()
    }

    private func showIcon() {
        let wanted = Settings.shared.string("Hub.TitleIcon")
        picture.isHidden = page.isEmpty || wanted == "None"
        picture.contentTintColor = .labelColor
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.image = wanted == "Colourful" ? SidebarIcon.colourful(page) ?? symbol(symbolName, 26, .semibold) : symbol(symbolName, 26, .semibold)
    }

    func scrolled(_ now: CGFloat) {
        let was = offset
        offset = now
        // Further down it is where it was.
        if min(was, 120) != min(now, 120) { arrange() }
        guard (now > 36) != isScrolled else { return }
        isScrolled.toggle()
        arrange()
        titled()
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private var titleHeight: CGFloat { isFlow ? 0 : 46 }
    private var extraHeight: CGFloat { extra.map { $0.fittingSize.height + 10 } ?? 0 }

    /// How high it is before the page is scrolled, which is where the page begins.
    var restingHeight: CGFloat { Self.top + 6 + titleHeight + extraHeight }

    private func arrange() {
        guard bounds.width > 0 else { return }
        let side = Self.side, icon: CGFloat = picture.isHidden ? 0 : 32, y = Self.top + 2 - offset
        picture.frame = NSRect(x: side, y: y + 3, width: icon, height: icon)
        let start = side + (icon > 0 ? icon + 10 : 0)
        title.frame = NSRect(x: start, y: y, width: max(min(title.intrinsicContentSize.width + 4, bounds.width - start - side), 40), height: 38)
        // It is gone before it comes to the buttons of the window.
        let seen = isFlow ? 0 : 1 - min(max((offset - 6) / 26, 0), 1)
        for view in [title, picture] as [NSView] where view.alphaValue != seen { view.alphaValue = seen }
        // The title goes on up, and the rest stays below the toolbar.
        let lowest = Self.top + 4
        var bottom = max(Self.top + 6 + titleHeight - offset, lowest)
        if let extra {
            extra.frame = NSRect(x: side, y: bottom, width: bounds.width - side * 2, height: extraHeight - 10)
            bottom += extraHeight
        }
        if heading != nil {
            groupHeading.frame = NSRect(x: side, y: bottom, width: min(groupHeading.intrinsicContentSize.width, bounds.width - side * 2), height: 24)
            bottom += 26
        }
        edge(bottom)
        back.show(isScrolled, animated: window != nil)
        shownHeight = bottom
    }

    /// How far down it covers the page now.
    private(set) var shownHeight: CGFloat = 0

    /// What is beside its words and buttons belongs to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit === title || hit === picture ? nil : hit
    }
}

/// A page that scrolls under its header, and says so when it has nothing.
class ScrollingPage: PageViewController {
    let scroll = NSScrollView()
    private(set) var pageHeader: PageHeader?
    private var empty: NSView?
    private var pending: CGFloat?
    private var scrolling: Any?

    override var bottomInset: CGFloat { didSet { inset() } }
    /// Room above the first row, for the toolbar, which pages with a picture at their top go under.
    var topInset: CGFloat { pageHeader?.restingHeight ?? 56 }

    override var offset: CGFloat {
        get { scroll.contentView.bounds.minY + scroll.contentInsets.top }
        set { pending = newValue > 0 ? newValue : nil }
    }

    func setHeader(_ header: PageHeader) { pageHeader = header }
    override var titleHeader: PageHeader? { pageHeader }

    override func loadView() {
        view = NSView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        view.add(scroll)
        // It goes on under the sidebars, and only what is in it keeps clear of them.
        activate(scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor))
        if let pageHeader {
            view.add(pageHeader)
            activate(pageHeader.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), pageHeader.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                     pageHeader.topAnchor.constraint(equalTo: view.topAnchor), pageHeader.heightAnchor.constraint(equalToConstant: 240))
            pageHeader.resized = { [weak self] in self?.inset() }
            pageHeader.titled = { [weak self] in self?.titleMoved() }
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.didScroll() }
        }
        inset()
    }

    deinit { scrolling.map(NotificationCenter.default.removeObserver) }

    /// What the sidebars cover of it.
    struct Sides: Equatable { var left: CGFloat = 0, right: CGFloat = 0 }
    private(set) var sides = Sides()
    /// Its layout leaves room for them itself, so that rows that scroll sideways go on under them.
    var keepsSides: Bool { false }
    func sidesChanged() {}

    func didScroll() { pageHeader?.scrolled(scroll.contentView.bounds.minY + scroll.contentInsets.top) }

    override func viewDidLayout() {
        super.viewDidLayout()
        inset()
    }

    private func inset() {
        guard isViewLoaded else { return }
        let safe = view.safeAreaInsets, sides = Sides(left: safe.left, right: safe.right)
        if sides != self.sides {
            self.sides = sides
            sidesChanged()
        }
        let new = NSEdgeInsets(top: topInset, left: keepsSides ? 0 : sides.left, bottom: bottomInset, right: keepsSides ? 0 : sides.right), was = scroll.contentInsets
        scroll.scrollerInsets.right = keepsSides ? sides.right : 0
        guard new.top != was.top || new.bottom != was.bottom || new.left != was.left || new.right != was.right else { return }
        let atTop = scroll.contentView.bounds.minY <= -scroll.contentInsets.top + 1
        scroll.contentInsets = new
        emptyTop?.constant = topInset
        if atTop { goTo(0) } else if new.left != was.left { goTo(scroll.contentView.bounds.minY + new.top) }
    }

    /// How far down it can be scrolled.
    var lowest: CGFloat { max((scroll.documentView?.frame.height ?? 0) + scroll.contentInsets.top + scroll.contentInsets.bottom - scroll.contentView.bounds.height, 0) }

    func goTo(_ offset: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: -scroll.contentInsets.left, y: offset - scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private var emptyTop: NSLayoutConstraint?

    /// Puts something in place of the list, or takes it away. Then the page goes back to where it was left.
    func settle(empty made: NSView?, below: CGFloat = 0) {
        empty?.removeFromSuperview()
        empty = made
        if let made {
            made.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(made, positioned: .above, relativeTo: scroll)
            let top = made.topAnchor.constraint(equalTo: view.topAnchor, constant: topInset + below)
            emptyTop = below == 0 ? top : nil
            activate(made.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), made.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
                     top, made.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -60))
        } else if let to = pending {
            pending = nil
            scroll.documentView?.layoutSubtreeIfNeeded()
            goTo(to)
        }
    }

    override func looksChanged() { pageHeader?.refresh() }
}
