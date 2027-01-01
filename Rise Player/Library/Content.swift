import AppKit
import Combine

/// A page of the hub. It is told when what it shows may have changed.
class PageViewController: NSViewController {
    /// Room left at the end for the media bar.
    var bottomInset: CGFloat = 0
    func reload() {}
    /// The same things are to be drawn another way.
    func looksChanged() {}
    /// Where the listener had got to, for coming back.
    var offset: CGFloat {
        get { 0 }
        set {}
    }
    /// Shows things this many steps larger, or smaller below nothing. Says whether there was such a size.
    @discardableResult
    func zoom(_ steps: Int) -> Bool { false }
    func canZoom(_ steps: Int) -> Bool { false }
    /// What is under the fingers stays there while it gets another size.
    private var pinchedAt: (point: NSPoint, when: TimeInterval)?
    private let pinch = Pinch()
    private var beforeSmart = -1

    /// Where the fingers are, in the window, if it was them that changed the size.
    var pinchPoint: NSPoint? { pinchedAt.flatMap { CACurrentMediaTime() - $0.when < 0.4 ? $0.point : nil } }

    override func magnify(with event: NSEvent) {
        guard canZoom(1) || canZoom(-1) else { return super.magnify(with: event) }
        pinchedAt = (event.locationInWindow, CACurrentMediaTime())
        pinch.take(event) { zoom($0) }
    }

    /// Two taps with two fingers: as large as it gets, and back.
    override func smartMagnify(with event: NSEvent) {
        guard canZoom(1) || canZoom(-1) else { return super.smartMagnify(with: event) }
        pinchedAt = (event.locationInWindow, CACurrentMediaTime())
        if canZoom(1) {
            beforeSmart = canZoom(2) ? -2 : -1
            zoom(-beforeSmart)
        } else {
            zoom(beforeSmart)
        }
    }

    /// Its title at the top, for pages that have one.
    var titleHeader: PageHeader? { nil }
    /// The picture and the name at its top, for pages about one thing.
    var heroTop: HeroTop?
    /// Groups of items for the window's toolbar, and those of them that have nothing to do now.
    var tools: [[NSToolbarItem]] { titleHeader?.tools ?? heroTop?.tools ?? [] }
    var hiddenTools: Set<NSToolbarItem.Identifier> = []
    func hide(_ item: NSToolbarItem, _ isOut: Bool) {
        let was = hiddenTools
        if isOut { hiddenTools.insert(item.itemIdentifier) } else { hiddenTools.remove(item.itemIdentifier) }
        if hiddenTools != was { titleMoved() }
    }
    var titleText: String? { titleHeader?.text ?? heroTop?.name }
    /// Its own title is out of sight.
    var isNameAway: Bool { titleHeader?.isTitleAway ?? heroTop?.isShown ?? false }
    func titleMoved() { RootViewController.current?.dressToolbar(for: self) }

    /// How it is sorted and shown, for the View menu.
    var arrangement: Arrangement? { nil }
    /// It is shown under the covers of Cover Flow, which have its picture and its name already.
    var isBelow = false
    /// The groups there are to go to.
    var jumps: Jumps? { nil }
    /// What the window takes on while this page is open.
    var glaze: NSColor? { didSet { if glaze != oldValue { glazeChanged() } } }
    var glazeChanged: () -> Void = {}
    /// Light or dark to suit the cover, where the listener wants that.
    var suited: NSAppearance? { didSet { if suited != oldValue { glazeChanged() } } }
}

final class ContentViewController: NSViewController {
    private(set) var page: PageViewController?
    private var offsets: [Page: CGFloat] = [:]
    private var shown: Page?
    private let tint = FillView()
    private var follow: Set<AnyCancellable> = []
    var isEmpty: Bool { page == nil }
    var barShown = false { didSet { page?.bottomInset = inset } }
    /// Where the page can be seen: beside the sidebar, and beside a panel that is pinned.
    let room = NSLayoutGuide()
    private var pageEnd: NSLayoutConstraint!
    /// What a pinned panel takes of the width.
    private(set) var sideInset: CGFloat = 0 { didSet { if sideInset != oldValue { pageEnd.constant = -sideInset } } }
    weak var bar: MediaBar?
    /// The sidebar at the end of the window, and the width that it and the page have between them.
    weak var panelItem: NSSplitViewItem?
    /// The whole window, which what lies over the page is placed in, so that it stays where it is when the page gets another width.
    weak var overAll: NSView?
    lazy var wholeWidth: () -> CGFloat = { [unowned self] in view.safeAreaRect.width }
    private var inset: CGFloat { barShown ? MediaBar.height + 32 : 16 }

    override func loadView() {
        view = NSView()
        view.add(tint)
        tint.fill(view)
        view.addLayoutGuide(room)
        pageEnd = room.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)
        activate(room.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor), pageEnd, room.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), room.bottomAnchor.constraint(equalTo: view.bottomAnchor))
        let centre = NotificationCenter.default
        let changes = [centre.publisher(for: .libraryChanged), centre.publisher(for: .playlistsChanged), centre.publisher(for: .recentChanged)]
        Publishers.MergeMany(changes).debounce(for: .milliseconds(150), scheduler: RunLoop.main).sink { [weak self] _ in self?.page?.reload() }.store(in: &follow)
        let settings = centre.publisher(for: .settingChanged).receive(on: RunLoop.main).compactMap { $0.object as? String }
        settings.filter { $0.hasPrefix("Privacy.") || $0.hasPrefix("Internet.") || $0 == "Library.SourceFilter" }
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main).sink { [weak self] _ in self?.page?.reload() }.store(in: &follow)
        // A theme sets many at once, and one drawing does for all of them.
        settings.filter { $0.hasPrefix("Look.") || $0.hasPrefix("Hub.WindowGlaze") || ["Hub.TitleIcon", "Player.AdaptiveAppTheme", "Player.AccentColour"].contains($0) }
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main).sink { [weak self] _ in
                self?.page?.looksChanged()
                self?.paint()
            }.store(in: &follow)
    }

    /// The window has the colour of its page, as strongly as the listener likes.
    private func paint() {
        let colour = page?.glaze
        let moves = Motion.isOn && view.window != nil
        if moves {
            let fade = CATransition()
            fade.duration = 0.25
            tint.layer?.add(fade, forKey: "fade")
        }
        tint.colour = Theme.glaze > 0 ? colour?.withAlphaComponent(Theme.glaze) : nil
        for part in page?.view.subviews ?? [] {
            (part as? PageHeader)?.glaze = tint.colour
            (part as? HeroTop)?.glaze = tint.colour
        }
        if view.window?.appearance != page?.suited { view.window?.appearance = page?.suited }
    }

    func show(_ new: Page) {
        if let shown, let page { offsets[shown] = page.offset }
        if case .search(let text) = new, let search = page as? SearchPage {
            shown = new
            return search.search(text)
        }
        let next = Self.make(new)
        page?.glazeChanged = {}
        leave()
        page = next
        shown = new
        addChild(next)
        next.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(next.view, positioned: .above, relativeTo: tint)
        activate(next.view.topAnchor.constraint(equalTo: view.topAnchor), next.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 next.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), next.view.trailingAnchor.constraint(equalTo: view.trailingAnchor))
        next.bottomInset = inset
        next.offset = offsets[new] ?? 0
        next.glazeChanged = { [weak self] in self?.paint() }
        paint()
        next.reload()
        let hero = (next as? HeroPage)?.hero
        if let hero { CardFlight.land(on: hero.cover, corners: { [weak hero] in hero.map { $0.cover.isRound ? $0.cover.bounds.width / 2 : Theme.coverCorners($0.cover.bounds.width) } ?? 0 }, in: view) }
        // It comes up a little, over the last one. Where a cover is at the top, that stays, and the rest settles in beside it.
        if let hero, !hero.isCompact {
            Motion.appear(next.view)
            hero.settle()
        } else { Motion.slideIn(next.view, by: CGVector(dx: 0, dy: next.view.superview?.isFlipped == true ? 12 : -12)) }
        Spare.giveBack()
    }

    private weak var leaving: NSView?

    /// The last page fades under the next one, and can no longer be used.
    private func leave() {
        leaving?.removeFromSuperview()
        guard let old = page else { return }
        old.removeFromParent()
        guard Motion.isOn, view.window != nil else { return old.view.removeFromSuperview() }
        leaving = old.view
        Motion.run(0.14, { old.view.animator().alphaValue = 0 }, then: { old.view.removeFromSuperview() })
    }

    /// Has the arrow keys go to what the page lists.
    func focus() {
        func list(in view: NSView) -> NSView? { view is NSTableView || view is NSCollectionView ? view : view.subviews.lazy.compactMap(list).first }
        if let list = (page?.view).flatMap(list) { view.window?.makeFirstResponder(list) }
    }

    static func make(_ page: Page) -> PageViewController {
        switch page {
        case .home: HomePage()
        case .playlists: PlaylistsPage()
        case .songs: SongsPage()
        case .albums: SectionPage(.albums)
        case .artists: SectionPage(.artists)
        case .videos: SectionPage(.videos)
        case .search(let text): SearchPage(text)
        case .album(let album): AlbumPage(album)
        case .artist(let name): ArtistPage(name)
        case .playlist(let playlist): PlaylistPage(playlist)
        case .custom(let page): page.make()
        }
    }
}

extension ContentViewController: PanelPlace {
    var panelArea: NSView { overAll ?? view }
    var panelLid: NSView? { overAll == nil ? bar : nil }
    var panelRoom: CGFloat { wholeWidth() }
    var panelFoot: NSView { bar ?? view }
    var isPanelFootShown: Bool { barShown }
    func give(_ width: CGFloat, isColumn: Bool) { sideInset = isColumn ? width : 0 }

    var panelMoves: [NSView] {
        func cards(in view: NSView) -> [NSView] {
            if let grid = view as? NSCollectionView { return grid.visibleItems().map(\.view) }
            return view.subviews.flatMap(cards)
        }
        return [bar].compactMap { $0 } + (page.map { cards(in: $0.view) } ?? [])
    }
}

/// A title with buttons that scrolls with its page, for `setHeader(_:height:)`.
@MainActor
func pageHeader(_ title: String, _ buttons: [NSView] = []) -> NSView {
    let holder = NSView()
    let words = label(title, 30, .bold)
    words.setAccessibilityRole(.init(rawValue: "AXHeading"))
    let row = stack(.horizontal, 8, buttons)
    holder.add(words, row)
    activate(words.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 24), words.topAnchor.constraint(equalTo: holder.topAnchor, constant: 4),
             words.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -24),
             row.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 24), row.topAnchor.constraint(equalTo: words.bottomAnchor, constant: 10))
    return holder
}

@MainActor
func addFolderButton() -> NSButton { commandButton("Add Folder…", "folder.badge.plus", primary: true) { Actions.addFolder() } }

@MainActor
func noMusic() -> NSView {
    Library.shared.isScanning
        ? EmptyView("waveform", "Reading your library", "Songs and videos appear here as they are found.")
        : EmptyView("music.note.list", "No music yet", "Add folders to your library to organise and play your music here.", button: addFolderButton())
}

/// Nothing fits the filters, which is not the same as having nothing.
@MainActor
func noMatches(_ arrangement: Arrangement) -> NSView {
    EmptyView("line.3.horizontal.decrease.circle", "No matches", "Nothing in your library fits these filters.", button: commandButton("Clear Filters", "xmark") { arrangement.clearFilter() })
}

/// The groups of a page, to go to one of them.
@MainActor
final class Jumps {
    let groups: [RowGroup]
    let letters: [JumpLetter]
    private let go: (Int) -> Void

    init(_ groups: [RowGroup], _ letters: [JumpLetter], go: @escaping (Int) -> Void) {
        self.groups = groups
        self.letters = letters
        self.go = go
    }

    /// Letters in a square, as they are few and known. Anything else is a list.
    func open(from view: NSView, _ rect: NSRect) {
        guard !letters.isEmpty else {
            let menu = NSMenu(menuItems())
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: view.isFlipped ? rect.maxY : rect.minY), in: view)
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = Letters(letters) { [weak self, weak popover] group in
            popover?.close()
            self?.go(group)
        }
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    func menuItems() -> [NSMenuItem] {
        letters.isEmpty ? groups.enumerated().map { place, group in ActionItem(group.title) { self.go(place) } }
            : letters.map { letter in
                let item = ActionItem(letter.letter) { if let group = letter.group { self.go(group) } }
                item.isEnabled = letter.group != nil
                return item
            }
    }

    private final class Letters: NSViewController {
        private let letters: [JumpLetter]
        private let pick: (Int) -> Void

        init(_ letters: [JumpLetter], pick: @escaping (Int) -> Void) {
            self.letters = letters
            self.pick = pick
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func loadView() {
            let buttons = letters.map { letter -> NSView in
                let button = ActionButton(title: letter.letter, image: nil) { [pick] in if let group = letter.group { pick(group) } }
                button.isBordered = false
                button.font = Typeface.font(15, .semibold)
                button.isEnabled = letter.group != nil
                button.size(36, 32)
                return button
            }
            let rows = stride(from: 0, to: buttons.count, by: 7).map { start in stack(.horizontal, 2, Array(buttons[start..<min(start + 7, buttons.count)])) }
            let column = stack(.vertical, 2, rows)
            view = NSView()
            view.add(column)
            column.fill(view, 12)
        }
    }
}
