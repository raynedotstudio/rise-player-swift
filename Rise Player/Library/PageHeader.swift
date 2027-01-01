import AppKit

/// The title of a page and its buttons. It stays at the top while the page scrolls behind it, smaller, with
/// the buttons beside the title when the listener wants them there.
final class PageHeader: NSView {
    private let back = SoftEdge()
    private let picture = NSImageView()
    private let title: NSTextField
    /// What can be done with the page, and then how it is shown, which goes at the other end of a row of their own.
    private let buttons: [NSView]
    private let commands: Int
    private let page: String
    private let symbolName: String
    private let keepsBeside: Bool
    /// Other things between the buttons and the page, such as the kinds of results of a search.
    var extra: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let extra { addSubview(extra) }
            needsLayout = true
            resized()
        }
    }
    /// The group that is at the top of the page, under the title while it is scrolled.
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
    /// Cover Flow has no room to spare, so it has them beside the title always.
    private(set) var isFlow = false

    /// Made small for covers that flow, or as large as it was.
    func setFlow(_ isIt: Bool, animated: Bool) {
        guard isIt != isFlow else { return }
        isFlow = isIt
        place(animated: animated)
    }
    private(set) var isScrolled = false
    private static let top: CGFloat = 52
    private static let side: CGFloat = 24

    init(_ words: String, page: String = "", symbol: String = "", buttons: [NSView], ends: [NSView] = [], beside: Bool = false) {
        title = label(words, 30, .bold)
        self.buttons = buttons + ends
        commands = buttons.count
        self.page = page
        symbolName = symbol
        keepsBeside = beside
        super.init(frame: .zero)
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
        for view in [picture, title] + self.buttons { addSubview(view) }
        showIcon()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var text: String {
        get { title.stringValue }
        set { title.stringValue = newValue; needsLayout = true }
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

    /// The settings that say how it looks have changed.
    func refresh() {
        showIcon()
        buttons.forEach {
            ($0 as? PullButton)?.refresh()
            ($0 as? LayoutSwitch)?.refresh()
        }
        place(animated: false)
    }

    private func showIcon() {
        let wanted = Settings.shared.string("Hub.TitleIcon")
        picture.isHidden = page.isEmpty || wanted == "None"
        picture.contentTintColor = .labelColor
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.image = wanted == "Colourful" ? SidebarIcon.colourful(page) ?? symbol(symbolName, 26, .semibold) : symbol(symbolName, 26, .semibold)
    }

    func scrolled(_ offset: CGFloat) {
        let now = offset > 24
        guard now != isScrolled else { return }
        isScrolled = now
        place(animated: true)
    }

    private var wantsBeside: Bool {
        if keepsBeside || isFlow { return true }
        switch Settings.shared.string("Hub.ButtonsBesideTitle") {
        case "Always": return true
        case "Never": return false
        default: return isScrolled
        }
    }

    private var isSmall: Bool { isScrolled || isFlow }

    private func place(animated: Bool) {
        let parts = [picture, title] + buttons + (extra.map { [$0] } ?? [])
        let were = parts.map { convert($0.frame, to: nil) }, start = buttons.first { !$0.isHidden }, wasBeside = start.map { $0.frame.minY < title.frame.maxY }
        arrange()
        if animated {
            // The commands would cross the title on their way to another row, and come in there instead.
            let jumps = start.map { $0.frame.minY < title.frame.maxY } != wasBeside, own = buttons.prefix(commands)
            for (part, was) in zip(parts, were) where !part.isHidden {
                if jumps, own.contains(where: { $0 === part }) { CoverFlights.appear(part, after: 0.08) } else { Motion.glide(part, from: was, scaled: part === title || part === picture) }
            }
        }
        resized()
    }

    override func layout() {
        super.layout()
        arrange()
    }

    private struct Plan {
        var height: CGFloat
        var title: NSRect
        var icon: NSRect
        var buttons: [NSRect]
        var hidesWords: Bool
        var extra: NSRect
    }

    private func plan(small: Bool, beside: Bool) -> Plan {
        let width = bounds.width
        let points: CGFloat = small ? 20 : 30
        let titleHeight: CGFloat = small ? 26 : 38
        let titleWidth = ceil((title.stringValue as NSString).size(withAttributes: [.font: Typeface.font(points, .bold)]).width) + 6
        let iconSide: CGFloat = picture.isHidden ? 0 : small ? 22 : 32
        let titleX = Self.side + (iconSide > 0 ? iconSide + 10 : 0)
        let gap: CGFloat = 8
        let all = (buttons.map { Self.width($0, short: false) }, buttons.map { Self.width($0, short: true) })
        func widths(_ short: Bool) -> [CGFloat] { short ? all.1 : all.0 }
        // Those that are hidden take no room.
        func total(_ all: [CGFloat]) -> CGFloat { all.reduce(0, +) + gap * CGFloat(max(all.filter { $0 > 0 }.count - 1, 0)) }
        var isBeside = beside && buttons.contains { !$0.isHidden }
        var short = false
        var room = width - Self.side * 2
        if isBeside {
            room -= titleX - Self.side + titleWidth + 16
            short = total(widths(false)) > room
            if short, total(widths(true)) > room { isBeside = false }
        }
        if !isBeside {
            room = width - Self.side * 2
            short = total(widths(false)) > room
        }
        let each = widths(short)
        let y = Self.top + (small ? 6 : 8)
        let height: CGFloat = 28
        let titleRoom = isBeside ? width - Self.side * 2 - total(each) - 16 - (titleX - Self.side) : width - titleX - Self.side
        let shownTitle = max(min(titleWidth, titleRoom), 40)
        // Right after the title, or under it. What says how the page is shown is at the other end in both.
        var x = isBeside ? titleX + shownTitle + 16 : Self.side
        let rowY = isBeside ? y + (titleHeight - height) / 2 : y + titleHeight + (small ? 6 : 10)
        let ends = bounds.width - Self.side - total(Array(each.dropFirst(commands)))
        let frames = each.enumerated().map { place, wide -> NSRect in
            if place == commands { x = max(x, ends) }
            defer { if wide > 0 { x += wide + gap } }
            return NSRect(x: x, y: rowY, width: wide, height: height)
        }
        var bottom = (isBeside || buttons.allSatisfy(\.isHidden) ? y + titleHeight : rowY + height) + (small ? 10 : 12)
        var extraFrame = NSRect.zero
        if let extra {
            let needed = extra.fittingSize.height
            extraFrame = NSRect(x: Self.side, y: bottom - 4, width: width - Self.side * 2, height: needed)
            bottom += needed + 6
        }
        return Plan(height: bottom, title: NSRect(x: titleX, y: y, width: shownTitle, height: titleHeight),
                    icon: NSRect(x: Self.side, y: y + (titleHeight - iconSide) / 2, width: iconSide, height: iconSide), buttons: frames, hidesWords: short, extra: extraFrame)
    }

    private static func width(_ view: NSView, short: Bool) -> CGFloat {
        if view.isHidden { return 0 }
        guard let button = view as? NSButton, button.image != nil else { return ceil(view.fittingSize.width) }
        if short { return 36 }
        return ceil(ButtonWidths.worded(button))
    }

    /// How high it is before the page is scrolled, which is where the page begins.
    var restingHeight: CGFloat {
        let always = keepsBeside || isFlow || Settings.shared.string("Hub.ButtonsBesideTitle") == "Always"
        return plan(small: isFlow, beside: always).height
    }

    private func arrange() {
        guard bounds.width > 0 else { return }
        var plan = plan(small: isSmall, beside: wantsBeside)
        title.font = Typeface.font(isSmall ? 20 : 30, .bold)
        title.frame = plan.title
        picture.frame = plan.icon
        for (view, frame) in zip(buttons, plan.buttons) {
            if let button = view as? NSButton, button.image != nil { button.imagePosition = plan.hidesWords ? .imageOnly : .imageLeading }
            view.frame = frame
        }
        extra?.frame = plan.extra
        if heading != nil {
            groupHeading.frame = NSRect(x: Self.side, y: plan.height - 4, width: min(groupHeading.intrinsicContentSize.width, bounds.width - Self.side * 2), height: 24)
            plan.height += 26
        }
        edge(plan.height)
        back.show(isScrolled, animated: window != nil)
        shownHeight = plan.height
    }

    /// How far down it covers the page now.
    private(set) var shownHeight: CGFloat = 0

    /// What is beside its words and buttons belongs to the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard local.y <= shownHeight else { return nil }
        let hit = super.hitTest(point)
        return hit === self ? (isScrolled ? self : nil) : hit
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

    func didScroll() { pageHeader?.scrolled(offset) }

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
