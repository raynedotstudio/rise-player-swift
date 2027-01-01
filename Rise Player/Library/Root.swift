import AppKit
import Combine

enum Page: Hashable {
    case home, playlists, songs, albums, artists, videos
    case search(String)
    case album(Entry), artist(String), playlist(Playlist)
    case custom(CustomPage)
}

/// The whole window: sidebar and pages, the media bar over them, and Now Playing over everything.
final class RootViewController: NSViewController, NSToolbarDelegate, NSSearchFieldDelegate, NSToolbarItemValidation {
    private(set) static weak var current: RootViewController?

    private let split = NSSplitViewController()
    private let sidebar = SidebarViewController()
    private let content = ContentViewController()
    private let bar = MediaBar()
    private var playing: NowPlayingViewController?
    private let beside = HubPanel()
    private let besideItem = NSSplitViewItem(sidebarWithViewController: PanelColumn())
    private var barBottom: NSLayoutConstraint!
    private let drop = DropOverlay()
    private var past: [Page] = []
    private var future: [Page] = []
    private(set) var page = Page.home
    private var toolbar: NSToolbar?
    private weak var searchItem: NSSearchToolbarItem?
    private var barWidth: [NSLayoutConstraint] = []
    private var follow: Set<AnyCancellable> = []

    var isShowingPlayer: Bool { playing != nil }
    /// How the open page is sorted and shown, and the groups on it.
    var arrangement: Arrangement? { isShowingPlayer ? nil : content.page?.arrangement }
    var jumps: Jumps? { isShowingPlayer ? nil : content.page?.jumps }
    private var side: NSSplitViewItem!
    private(set) var edge: SystemEdge!
    var panel: NowPlayingViewController.Panel? { playing?.panel ?? beside.panel }
    /// Where the cover of what plays is on the screen, as long as it is shown.
    var playingFrame: NSRect? { playing?.coverFrame }

    override func loadView() {
        let view = DropView()
        view.drop = drop
        self.view = view
        Self.current = self

        side = NSSplitViewItem(sidebarWithViewController: sidebar)
        layoutSidebar()
        let main = NSSplitViewItem(viewController: content)
        main.minimumThickness = 460
        // Pages go on under the sidebars, which are glass over them.
        if #available(macOS 26.0, *) { main.automaticallyAdjustsSafeAreaInsets = true }
        split.addSplitViewItem(side)
        split.addSplitViewItem(main)
        edge = SystemEdge(over: main)
        besideItem.canCollapseFromWindowResize = false
        // The page makes room, and the window stays as it is.
        besideItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        besideItem.minimumThickness = 300
        besideItem.maximumThickness = 560
        besideItem.isCollapsed = true
        split.addSplitViewItem(besideItem)
        content.panelItem = besideItem
        content.wholeWidth = { [unowned self] in split.splitView.bounds.width - (side.isCollapsed ? 0 : sidebar.view.frame.width) }
        addChild(split)
        view.add(split.view)
        split.view.fill(view)

        content.view.add(bar)
        bar.isHidden = true
        barBottom = bar.bottomAnchor.constraint(equalTo: content.view.bottomAnchor, constant: -16)
        activate(barBottom, bar.centerXAnchor.constraint(equalTo: content.room.centerXAnchor))
        layoutBar()
        content.bar = bar
        content.overAll = view
        beside.attach(to: content, of: self)
        beside.changed = { [weak self] in
            guard let self else { return }
            bar.panel = beside.panel
            toolbar?.validateVisibleItems()
        }

        besideItem.publisher(for: \.isCollapsed).receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.clearToolbar(self.isCovered) } }
        }.store(in: &follow)

        view.add(drop)
        drop.fill(view)
        NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification).sink { [weak self] note in
            MainActor.assumeIsolated { if let self, self.isCovered, note.object as? NSWindow === self.view.window { self.clearToolbar(true, fullScreen: true) } }
        }.store(in: &follow)
        Notices.attach(to: view)

        Player.shared.$now.receive(on: RunLoop.main).sink { [weak self] now in self?.nowChanged(now) }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Look.BarWidth" { self?.layoutBar() }
            if note.object as? String == "Hub.Pane" { self?.layoutSidebar() }
        }.store(in: &follow)

        go(startPage(), remember: false)
        // A new listener is shown around first, and finds the library behind that.
        if !Settings.shared.bool("Player.StartInContentHub"), Settings.shared.bool("Player.HasSeenWelcome"), Player.shared.now == nil { showEmptyPlayer() }
    }

    private var isPlaced = false

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !isPlaced, view.window != nil, view.bounds.width > 0 else { return }
        isPlaced = true
        // The width the listener left it at is only known to the split view once it has a name.
        DispatchQueue.main.async { [split, weak self] in
            split.splitView.setPosition(230, ofDividerAt: 0)
            // One that runs beside the listener's own leaves theirs alone.
            if !Folders.isAside { split.splitView.autosaveName = "Main 3" }
            self?.beside.restore()
            if let self { clearToolbar(isCovered) }
        }
    }

    /// Wide enough for words, or as narrow as the window's own buttons allow.
    private func layoutSidebar() {
        let narrow = Settings.shared.string("Hub.Pane") == "Icons"
        sidebar.isNarrow = narrow
        // In this order, as the least may never be more than the most.
        if narrow {
            side.minimumThickness = 92
            side.maximumThickness = 92
        } else {
            side.maximumThickness = 380
            side.minimumThickness = 200
        }
    }

    private func startPage() -> Page {
        let settings = Settings.shared
        let args = ["chosen": settings.string("Hub.StartPage"), "last": settings.string("Hub.LastPage")]
        let name = (try? Core.call("settings.startPage", args)).flatMap(Core.object) as? String ?? "home"
        if name == "explore", let explore = Places.explore { return .custom(explore) }
        return ["search": .search(""), "songs": .songs, "albums": .albums, "artists": .artists, "playlists": .playlists, "videos": .videos][name] ?? .home
    }

    private func layoutBar() {
        NSLayoutConstraint.deactivate(barWidth)
        let wide = bar.widthAnchor.constraint(equalTo: content.room.widthAnchor, constant: -32)
        // Weaker than the split view (260), or the page would shrink to what suits the bar, and stronger than
        // the glass (250), which would be no wider than it has to be.
        wide.priority = .init(255)
        barWidth = [wide]
        if Settings.shared.string("Look.BarWidth") != "Full" { barWidth.append(bar.widthAnchor.constraint(lessThanOrEqualToConstant: 800)) }
        NSLayoutConstraint.activate(barWidth)
    }

    private var wasVideo: String?

    private func nowChanged(_ now: NowPlaying?) {
        showBar(now != nil)
        guard let now else {
            wasVideo = nil
            hidePlayer()
            return
        }
        if emptyPlayer != nil {
            hideEmptyPlayer()
            if !PopOut.shared.isShown { showPlayer() }
        }
        // A video is there to be seen, so it opens by itself, once.
        if now.isVideo, wasVideo != now.path, !PopOut.shared.isShown { showPlayer() }
        wasVideo = now.isVideo ? now.path : nil
    }

    /// The bar comes up from under the window, and goes back there.
    private func showBar(_ isShown: Bool) {
        guard content.barShown != isShown else { return }
        content.barShown = isShown
        if isShown {
            if bar.isHidden {
                barBottom.constant = 124
                bar.alphaValue = 0
                bar.isHidden = false
                content.view.layoutSubtreeIfNeeded()
            }
            Motion.run(0.32, { barBottom.animator().constant = -16; bar.animator().alphaValue = 1 })
        } else {
            Motion.run(0.18, { barBottom.animator().constant = 124; bar.animator().alphaValue = 0 }, then: { if !self.content.barShown { self.bar.isHidden = true } })
        }
    }

    // MARK: Pages

    func go(_ page: Page, remember: Bool = true) {
        // The page is in the main window, which the small player has sent away.
        PopOut.shared.close(asked: true)
        hidePlayer()
        hideEmptyPlayer()
        guard page != self.page || content.isEmpty else { return }
        if remember, !content.isEmpty {
            // Every letter typed is not a page of its own.
            if case .search = self.page, case .search = page {} else { past.append(self.page); future = [] }
        }
        show(page)
    }

    func replace(_ page: Page) { show(page) }

    private func show(_ page: Page) {
        self.page = page
        edge.height = 0
        content.show(page)
        sidebar.select(page)
        findChanged()
        var names: [Page: String] = [.home: "home", .songs: "songs", .albums: "albums", .artists: "artists", .playlists: "playlists", .videos: "videos"]
        if let explore = Places.explore { names[.custom(explore)] = "explore" }
        if case .search = page { names[page] = "search" }
        if let name = names[page] { Settings.shared.set("Hub.LastPage", name) }
        toolbar?.validateVisibleItems()
    }

    var canGoBack: Bool { isShowingPlayer || !past.isEmpty }
    var canGoForward: Bool { !isShowingPlayer && !future.isEmpty }
    var isSidebarShown: Bool { !side.isCollapsed }
    func canZoom(_ steps: Int) -> Bool { !isCovered && content.page?.canZoom(steps) == true }
    func zoom(_ steps: Int) { if canZoom(steps) { content.page?.zoom(steps) } }
    /// Presses one of the page's own buttons in the toolbar, for the menu bar.
    func canUse(tool name: String) -> Bool { !isCovered && tool(name) != nil }
    func use(tool name: String) { (tool(name) as? ToolItem)?.pressed() }
    private func tool(_ name: String) -> NSToolbarItem? {
        guard let page = content.page else { return nil }
        return page.tools.joined().first { $0.label == name && !page.hiddenTools.contains($0.itemIdentifier) }
    }

    func toggleSidebar() { split.toggleSidebar(nil) }

    @objc func back() {
        guard !isShowingPlayer else { return hidePlayer() }
        guard let page = past.popLast() else { return }
        future.append(self.page)
        show(page)
    }

    @objc func forward() {
        guard let page = future.popLast() else { return }
        past.append(self.page)
        show(page)
    }

    // MARK: Finding

    /// What the field in the toolbar looks among. Only a page about one thing has that, and the whole library is searched on its own page.
    private var finds: Finds? { (content.page as? Finds).flatMap { $0.findsIn == nil ? nil : $0 } }

    /// Another page is open, or it is about something else now, where nothing is looked for yet.
    func findChanged() {
        if let searchItem {
            if searchItem.searchField.currentEditor() != nil { searchItem.endSearchInteraction() }
            searchItem.searchField.stringValue = ""
            searchItem.searchField.placeholderString = finds?.findsIn.map { "Find in \($0)" }
        }
        clearToolbar(isCovered)
    }

    /// On a page about one thing it looks there, and anywhere else in the whole library.
    func focusSearch() {
        hidePlayer()
        hideEmptyPlayer()
        finds == nil ? openSearch() : searchItem?.beginSearchInteraction()
    }

    /// The page to search all there is, ready to be typed on.
    func openSearch() {
        if content.page is SearchPage { hidePlayer() } else { go(.search("")) }
        (content.page as? SearchPage)?.begin()
    }

    // MARK: Now Playing

    func showPlayer(_ panel: NowPlayingViewController.Panel? = nil, animated: Bool = true) {
        guard Player.shared.now != nil else { return }
        if let playing {
            if let panel { playing.show(panel) }
            return
        }
        PopOut.shared.close()
        // What is open beside the page stays open beside the player, and the other way round.
        let panel = panel ?? beside.panel
        let player = NowPlayingViewController()
        playing = player
        addChild(player)
        player.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(player.view, positioned: .above, relativeTo: split.view)
        player.view.fill(view)
        if let panel { player.show(panel, animated: false) }
        clearToolbar(true)
        view.window?.makeFirstResponder(nil)
        player.view.alphaValue = 0
        // What is covered should be neither drawn nor read out.
        Motion.run(animated ? 0.28 : 0, { player.view.animator().alphaValue = 1 }, then: {
            guard self.playing === player else { return }
            self.split.view.isHidden = true
            self.beside.show(nil, animated: false)
        })
        let from = bar.flight, to = player.flight
        guard animated, content.barShown, to.view != nil, view.window != nil else { return }
        view.layoutSubtreeIfNeeded()
        fly(from.image, from: from.frame, to: { [weak player] in player?.flight.frame }, corners: (Theme.coverCorners(from.frame.width), to.corners), over: player, hiding: from.view)
    }

    /// The bar's cover is only hidden, but the page's has two places, and says itself where it is once it is back.
    private func fly(_ image: NSImage?, from: NSRect, to: @escaping () -> NSRect?, corners: (CGFloat, CGFloat), over page: NowPlayingViewController, hiding cover: NSView) {
        page.isCoverAway = true
        FlyingCover.fly(image, in: view, from: view.convert(from, from: nil), to: { [weak self] in to().flatMap { self?.view.convert($0, from: nil) } }, corners: corners, hiding: [cover]) { [weak page] in page?.isCoverAway = false }
    }

    func hidePlayer(animated: Bool = true) {
        guard let player = playing else { return }
        let panel = player.panel, from = player.flight, start = from.frame
        playing = nil
        player.willLeave()
        Spare.giveBack()
        split.view.isHidden = false
        beside.show(panel?.applies == true ? panel : nil, animated: false)
        clearToolbar(false)
        Motion.run(animated ? 0.2 : 0, { player.view.animator().alphaValue = 0 }, then: {
            player.view.removeFromSuperview()
            player.removeFromParent()
        })
        let to = bar.flight
        guard animated, content.barShown, let start, from.view != nil, view.window != nil else { return }
        view.layoutSubtreeIfNeeded()
        fly(to.image, from: start, to: { [weak bar] in bar?.flight.frame }, corners: (from.corners, Theme.coverCorners(to.frame.width)), over: player, hiding: to.view)
    }

    // MARK: The player before anything plays

    private(set) var emptyPlayer: EmptyPlayer?

    private func showEmptyPlayer() {
        let made = EmptyPlayer { [weak self] in self?.hideEmptyPlayer() }
        emptyPlayer = made
        view.addSubview(made, positioned: .above, relativeTo: split.view)
        made.translatesAutoresizingMaskIntoConstraints = false
        made.fill(view)
        split.view.isHidden = true
        // The window has its toolbar only after this.
        DispatchQueue.main.async { [weak self] in if self?.emptyPlayer != nil { self?.clearToolbar(true) } }
    }

    private func hideEmptyPlayer() {
        guard let old = emptyPlayer else { return }
        emptyPlayer = nil
        old.removeFromSuperview()
        split.view.isHidden = false
        clearToolbar(false)
    }

    func togglePlayer() { isShowingPlayer ? hidePlayer() : showPlayer() }

    func showPanel(_ panel: NowPlayingViewController.Panel) {
        if let playing { playing.toggle(panel) } else { showPlayer(panel) }
    }

    /// Opens or closes the queue or the lyrics, beside whatever is open.
    func togglePanel(_ panel: NowPlayingViewController.Panel) { isShowingPlayer ? showPanel(panel) : beside.show(beside.panel == panel ? nil : panel) }

    func fullScreenChanged() {
        clearToolbar(isCovered)
        playing?.fullScreenChanged()
    }
    /// Whether the key was for the covers of Cover Flow.
    func flowTakes(_ event: NSEvent) -> Bool { !isShowingPlayer && emptyPlayer == nil && (content.page as? GridPage)?.flow?.take(event) == true }
    /// Whether the key was for the menu of a disc.
    func pressed(_ event: NSEvent) -> Bool { playing?.pressed(event) ?? false }

    // MARK: The toolbar

    private var isCovered: Bool { isShowingPlayer || emptyPlayer != nil }

    /// A page has other things to do, or its title is in sight again, or no more.
    func dressToolbar(for page: PageViewController) { if page === content.page { clearToolbar(isCovered) } }

    /// What the window is called, and whether that is to be seen in it.
    var windowTitle: (words: String, isShown: Bool) { (content.page?.titleText ?? pageName, !isCovered && content.page?.isNameAway == true) }

    private var pageName: String {
        switch page {
        case .custom(let page): page.title
        case .album(let album): album.title
        case .artist(let name): name
        case .playlist(let playlist): playlist.name
        default: "Rise Player"
        }
    }

    private var pageItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    /// The page's own items come between the title and the field to find things.
    private func layTools() {
        guard let toolbar else { return }
        let groups = content.page?.tools ?? []
        pageItems = Dictionary(uniqueKeysWithValues: groups.joined().map { ($0.itemIdentifier, $0) })
        var wanted = Self.leading
        for (place, group) in groups.enumerated() { wanted += (place > 0 ? [.space] : []) + group.map(\.itemIdentifier) }
        wanted += Self.ends
        if toolbar.itemIdentifiers != wanted { toolbar.itemIdentifiers = wanted }
    }

    /// Over what plays it has what closes that or pops it out, beside the window's buttons. In full screen it would only lie
    /// over the picture, and the page has them itself.
    private func clearToolbar(_ isClear: Bool, fullScreen: Bool? = nil) {
        guard let toolbar, let window = view.window else { return }
        layTools()
        let page = content.page
        for item in toolbar.items {
            // What is over the page brings its own.
            if Self.playerItems.contains(item.itemIdentifier) {
                let isOut = !isClear || item.itemIdentifier == Self.popItem && !isShowingPlayer
                if item.isHidden != isOut { item.isHidden = isOut }
                continue
            }
            // The divider of a sidebar that is shut would be a line with nothing beside it, and not every page has something to find.
            let isOut = isClear || item.itemIdentifier == Self.trailing && besideItem.isCollapsed || item.itemIdentifier == Self.search && finds == nil
                || page?.hiddenTools.contains(item.itemIdentifier) == true || page?.heroTop?.isOut(item.itemIdentifier) == true
            if item.isHidden != isOut { item.isHidden = isOut }
        }
        let isVisible = !isClear || !(fullScreen ?? window.styleMask.contains(.fullScreen))
        if toolbar.isVisible != isVisible { toolbar.isVisible = isVisible }
        NotificationCenter.default.post(name: .pageTitled, object: nil)
        // It only knows its buttons again once they are back.
        if !isClear { DispatchQueue.main.async { toolbar.validateVisibleItems() } }
    }

    private static let closeItem = NSToolbarItem.Identifier("Close Now Playing")
    private static let popItem = NSToolbarItem.Identifier("Pop-Out Player")
    private static let playerItems = [closeItem, popItem]
    private static let backItem = NSToolbarItem.Identifier("Back")
    private static let forwardItem = NSToolbarItem.Identifier("Forward")
    private static let search = NSToolbarItem.Identifier("Search")
    /// Keeps the others out of the sidebar at the end of the window.
    private static let trailing = NSToolbarItem.Identifier("Trailing")

    func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "Main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        self.toolbar = toolbar
        return toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.leading + Self.ends
    }

    private static let leading: [NSToolbarItem.Identifier] = playerItems + [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, backItem, forwardItem, .flexibleSpace]
    private static let ends = [search, trailing]

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) + [.space] + pageItems.keys }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if let item = pageItems[id] { return item }
        if id == Self.search {
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.delegate = self
            item.searchField.target = self
            item.searchField.action = #selector(lookFor)
            item.preferredWidthForSearchField = 180
            // That is only what it is at the least, as long as there is room.
            item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
            searchItem = item
            return item
        }
        if id == Self.trailing { return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 1) }
        let isBack = id == Self.backItem
        let item = NSToolbarItem(itemIdentifier: id)
        if Self.playerItems.contains(id) {
            let isClose = id == Self.closeItem
            item.label = id.rawValue
            item.toolTip = isClose ? item.label : Shortcuts.tip("Open pop-out player", "compactOverlay")
            item.image = NSImage(systemSymbolName: isClose ? "xmark" : "pip.enter", accessibilityDescription: item.label)
            item.target = self
            item.action = isClose ? #selector(closePlayer) : #selector(popOut)
            item.isBordered = true
            item.isHidden = true
            return item
        }
        item.label = isBack ? "Back" : "Forward"
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: isBack ? "chevron.left" : "chevron.right", accessibilityDescription: item.label)
        item.target = self
        item.action = isBack ? #selector(back) : #selector(forward)
        item.isNavigational = true
        item.isBordered = true
        return item
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        Self.playerItems.contains(item.itemIdentifier) ? true : item.itemIdentifier == Self.backItem ? !past.isEmpty : item.itemIdentifier != Self.forwardItem || !future.isEmpty
    }

    @objc private func closePlayer() {
        hidePlayer()
        hideEmptyPlayer()
    }

    @objc private func popOut() { Commands.run("compactOverlay") }

    func controlTextDidChange(_ obj: Notification) { lookFor() }

    @objc private func lookFor() { finds?.find(searchItem?.searchField.stringValue ?? "") }

    /// Return leaves the field for what was found, and Escape looks for nothing, and then leaves it too.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): content.focus()
        case #selector(NSResponder.cancelOperation(_:)):
            if textView.string.isEmpty { return leaveField() }
            searchItem?.searchField.stringValue = ""
            lookFor()
        default: return false
        }
        return true
    }

    private func leaveField() -> Bool {
        searchItem?.endSearchInteraction()
        content.focus()
        return true
    }
}

/// Takes files dropped anywhere on the window: folders join the library, and files play.
final class DropView: NSView {
    weak var drop: DropOverlay?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func urls(_ info: NSDraggingInfo) -> [URL] {
        guard info.draggingSource == nil else { return [] }
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = urls(sender)
        guard !urls.isEmpty else { return [] }
        drop?.show(folder: urls.allSatisfy(\.hasDirectoryPath))
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { drop?.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { drop?.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = urls(sender)
        // The files of a film's disc are a folder too, but there to be played.
        if urls.count == 1, urls[0].hasDirectoryPath, Discs.address(of: urls[0]) != nil { Discs.shared.open(urls[0]) }
        else if urls.allSatisfy(\.hasDirectoryPath) { Actions.add(folders: urls) } else { Player.shared.open(urls) }
        return true
    }
}

final class DropOverlay: NSView {
    private let words = label("", 24, .semibold)
    private let picture = NSImageView(image: symbol("folder.badge.plus", 54, .light))

    init() {
        super.init(frame: .zero)
        isHidden = true
        let blur = NSVisualEffectView()
        blur.blendingMode = .withinWindow
        blur.material = .hudWindow
        blur.state = .active
        add(blur)
        blur.fill(self)
        picture.contentTintColor = .controlAccentColor
        let column = stack(.vertical, 16, [picture, words])
        column.alignment = .centerX
        add(column)
        activate(column.centerXAnchor.constraint(equalTo: centerXAnchor), column.centerYAnchor.constraint(equalTo: centerYAnchor))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(folder: Bool) {
        words.stringValue = folder ? "Drop folder to add to library" : "Drop to play"
        picture.image = symbol(folder ? "folder.badge.plus" : "play.circle", 54, .light)
        isHidden = false
    }
}
