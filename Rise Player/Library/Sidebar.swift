import AppKit
import Combine

/// The system tells each row how large it is to be, also when that is changed in System Settings meanwhile. It sizes words and
/// symbols by itself, but not pictures.
private final class SidebarCell: NSTableCellView {
    var width: NSLayoutConstraint?
    var sized: (NSTableView.RowSizeStyle) -> Void = { _ in }

    override var rowSizeStyle: NSTableView.RowSizeStyle { didSet { fit() } }

    func fit() {
        guard let width, [.small, .medium, .large].contains(rowSizeStyle) else { return }
        let side = SidebarIcon.side(rowSizeStyle)
        width.constant = side
        if let image = imageView?.image, !image.isTemplate, image.size.width != side { image.size = NSSize(width: side, height: side); imageView?.needsDisplay = true }
        sized(rowSizeStyle)
    }
}

/// Pages down the side, in the order and the groups the listener gave them.
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    fileprivate final class Node: NSObject {
        let id: String
        let title: String
        var symbol = ""
        var colourful = ""
        var page: Page?
        var children: [Node] = []
        /// It has a heading rather than a picture.
        var isHeading = false
        var isCollapsible = false
        var isExpanded = true
        /// Of the layout, so it can be moved about.
        var isArranged = true

        init(_ id: String, _ title: String) {
            self.id = id
            self.title = title
        }
    }

    private let outline = SidebarOutline()
    private let settings = ActionButton(title: " Settings", image: nil) { SettingsWindow.show() }
    private let profile = ProfileButton()
    private var settingsLeading: [NSLayoutConstraint] = []
    private var profileLeading: [NSLayoutConstraint] = []
    private var footHeights: [NSLayoutConstraint] = []
    /// Of the rows, which the two at the foot go by too.
    private var rowSize = NSTableView.RowSizeStyle.medium
    private var nodes: [Node] = []
    private var isSelecting = false
    private var isLoading = false
    private var selected = Page.home
    private var follow: Set<AnyCancellable> = []
    /// Pictures and no words.
    var isNarrow = false {
        didSet {
            guard isNarrow != oldValue, isViewLoaded else { return }
            dressSettings()
            reload()
        }
    }

    override func loadView() {
        view = NSView()
        outline.style = .sourceList
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 8
        let column = NSTableColumn(identifier: .init("main"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = self
        outline.delegate = self
        outline.registerForDraggedTypes([.fileURL])
        outline.menu = NSMenu()
        outline.menu?.delegate = self
        outline.setAccessibilityLabel("Sidebar")

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        settings.isBordered = false
        settings.imageHugsTitle = true
        settings.font = Typeface.font(13)
        settings.toolTip = "Settings"
        settings.setAccessibilityLabel("Settings")
        view.add(scroll, profile, settings)
        profileLeading = [profile.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 25), profile.centerXAnchor.constraint(equalTo: view.centerXAnchor)]
        footHeights = [profile, settings].map { $0.heightAnchor.constraint(equalToConstant: 28) }
        rowSize = outline.effectiveRowSizeStyle
        NSLayoutConstraint.activate(footHeights)
        activate(profile.bottomAnchor.constraint(equalTo: settings.topAnchor),
                 profile.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -10))
        settingsLeading = [settings.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 25), settings.centerXAnchor.constraint(equalTo: view.centerXAnchor)]
        activate(scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: profile.topAnchor, constant: -8),
                 settings.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10))
        dressSettings()

        let centre = NotificationCenter.default
        Publishers.Merge3(centre.publisher(for: .playlistsChanged), centre.publisher(for: .placesChanged), centre.publisher(for: ExploreSource.changed)).debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }.store(in: &follow)
        centre.publisher(for: .settingChanged).compactMap { $0.object as? String }.filter { ["Hub.PlaylistsInPane", "Hub.ColourfulIcons", SidebarLayout.key].contains($0) }
            .debounce(for: .milliseconds(20), scheduler: RunLoop.main).sink { [weak self] _ in
                self?.dressSettings()
                self?.reload()
            }.store(in: &follow)
        reload()
    }

    private func dressSettings() {
        let side = SidebarIcon.side(rowSize), points: CGFloat = rowSize == .small ? 11 : rowSize == .large ? 15 : 13
        settings.image = ProfileButton.centred(Settings.shared.bool("Hub.ColourfulIcons") ? SidebarIcon.image("settings", side: side) : symbol("gearshape", points + 1), side)
        for button in [settings, profile] { button.font = Typeface.font(points) }
        for height in footHeights { height.constant = rowSize == .small ? 24 : rowSize == .large ? 32 : 28 }
        (profile.side, profile.points) = (side, points + 1)
        settings.imagePosition = isNarrow ? .imageOnly : .imageLeading
        settingsLeading[0].isActive = !isNarrow
        settingsLeading[1].isActive = isNarrow
        profile.isNarrow = isNarrow
        profile.dress()
        profileLeading[0].isActive = !isNarrow
        profileLeading[1].isActive = isNarrow
    }

    // MARK: What it has

    private static let pages: [String: Page] = ["home": .home, "search": .search(""), "playlists": .playlists, "songs": .songs, "albums": .albums, "artists": .artists, "videos": .videos]

    private func node(_ page: CustomPage) -> Node {
        let made = Node(page.id, page.title)
        made.symbol = page.symbol
        made.colourful = page.colourful
        made.page = .custom(page)
        return made
    }

    private func nodes(_ entries: [SidebarEntry], isInGroup: Bool = false) -> [Node] {
        entries.filter(\.visible).flatMap { entry -> [Node] in
            if let group = entry.group {
                let showsTitle = (group.showHeader || group.collapsible) && !isNarrow
                let inside = nodes(group.items, isInGroup: showsTitle)
                // A group with nothing to show, such as the devices while there are none, isn't there.
                guard !inside.isEmpty else { return [] }
                guard showsTitle else { return inside }
                let made = Node(entry.id, SidebarLayout.title(entry))
                made.children = inside
                made.isHeading = !isInGroup
                made.symbol = SidebarIcon.symbolName(entry.id)
                made.colourful = entry.id
                made.isCollapsible = group.collapsible
                made.isExpanded = group.expanded || !group.collapsible
                return [made]
            }
            func arranged(_ pages: [CustomPage]) -> [Node] { pages.map(node) }
            switch entry.id {
            case "explore": return arranged([Places.explore].compactMap { $0 })
            case "devices": return arranged(Places.devices)
            case "cd": return arranged(Places.discs.filter { $0.colourful != "dvd" })
            case "dvd": return arranged(Places.discs.filter { $0.colourful == "dvd" })
            default:
                guard let page = Self.pages[entry.id] else { return [] }
                let made = Node(entry.id, SidebarLayout.title(entry))
                made.symbol = SidebarIcon.symbolName(entry.id)
                made.colourful = entry.id
                made.page = page
                return [made]
            }
        }
    }

    private func reload() {
        nodes = nodes(SidebarLayout.read())
        let playlists = Settings.shared.bool("Hub.PlaylistsInPane") ? Playlists.all() : []
        if !playlists.isEmpty {
            let made = playlists.map { playlist -> Node in
                let one = Node("playlist:" + playlist.filePath, playlist.name)
                let isFavourites = Playlists.isFavourites(playlist)
                one.symbol = isFavourites ? "star" : "music.note.list"
                one.colourful = isFavourites ? "favourites" : "playlists"
                one.page = .playlist(playlist)
                one.isArranged = false
                return one
            }
            if isNarrow {
                nodes += made
            } else {
                let heading = Node("playlists-heading", "Your Playlists")
                heading.isHeading = true
                heading.isArranged = false
                heading.children = made
                nodes.append(heading)
            }
        }
        isLoading = true
        outline.reloadData()
        func open(_ nodes: [Node]) {
            for node in nodes where !node.children.isEmpty {
                if node.isExpanded { outline.expandItem(node) }
                open(node.children)
            }
        }
        open(nodes)
        isLoading = false
        select(selected)
    }

    private func matches(_ node: Node, _ page: Page) -> Bool {
        guard let mine = node.page else { return false }
        switch (mine, page) {
        case (.search, .search), (.albums, .album), (.artists, .artist): return true
        case (.playlist(let a), .playlist(let b)): return a.filePath == b.filePath
        default: return mine == page
        }
    }

    func select(_ page: Page) {
        selected = page
        guard isViewLoaded else { return }
        isSelecting = true
        defer { isSelecting = false }
        let rows = (0..<outline.numberOfRows).compactMap { row in (outline.item(atRow: row) as? Node).map { (row, $0) } }
        var row = rows.first { matches($0.1, page) }?.0
        if row == nil, case .playlist = page { row = rows.first { $0.1.id == "playlists" }?.0 }
        if let row { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }

    // MARK: The outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Node)?.children.count ?? nodes.count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Node)?.children[index] ?? nodes[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !(item as! Node).children.isEmpty }
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { (item as! Node).isHeading }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as! Node).page != nil }
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { (item as! Node).isCollapsible }
    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool { (item as! Node).isCollapsible }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let node = item as! Node
        let cell = SidebarCell()
        cell.toolTip = isNarrow ? node.title : nil
        let words = label(node.title)
        if node.isHeading {
            cell.add(words)
            cell.textField = words
            activate(words.centerYAnchor.constraint(equalTo: cell.centerYAnchor), words.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                     words.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
            return cell
        }
        let picture = NSImageView()
        let side = SidebarIcon.side(outline.effectiveRowSizeStyle), width = picture.widthAnchor.constraint(equalToConstant: side)
        picture.image = SidebarIcon.image(node.colourful, symbol: node.symbol, side: side)
        picture.setAccessibilityLabel(isNarrow ? node.title : nil)
        cell.add(picture)
        cell.imageView = picture
        activate(picture.centerYAnchor.constraint(equalTo: cell.centerYAnchor), width)
        cell.width = width
        cell.sized = { [weak self] style in
            guard let self, style != rowSize else { return }
            rowSize = style
            dressSettings()
        }
        guard !isNarrow else {
            picture.centerXAnchor.constraint(equalTo: cell.centerXAnchor).isActive = true
            return cell
        }
        cell.add(words)
        cell.textField = words
        activate(picture.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), words.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 7),
                 words.centerYAnchor.constraint(equalTo: cell.centerYAnchor), words.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4))
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSelecting, !isLoading, let page = (outline.item(atRow: outline.selectedRow) as? Node)?.page else { return }
        if case .search = page { RootViewController.current?.openSearch() } else { RootViewController.current?.go(page) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) { folded(notification, true) }
    func outlineViewItemDidCollapse(_ notification: Notification) { folded(notification, false) }

    private func folded(_ note: Notification, _ isOpen: Bool) {
        guard !isLoading, let node = note.userInfo?["NSObject"] as? Node, node.isCollapsible else { return }
        node.isExpanded = isOpen
        SidebarLayout.keep(SidebarLayout.change(node.id, in: SidebarLayout.read()) { $0.group?.expanded = isOpen })
    }

    // MARK: Songs dropped on a playlist

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard index == NSOutlineViewDropOnItemIndex, case .playlist = (item as? Node)?.page else { return [] }
        return .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard case .playlist(let playlist) = (item as? Node)?.page else { return false }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let paths = urls.filter(Core.isMedia).map(\.path)
        guard !paths.isEmpty else { return false }
        Actions.add(paths, to: playlist)
        return true
    }
}

extension SidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let node = outline.item(atRow: outline.clickedRow) as? Node
        if case .playlist(let playlist) = node?.page {
            let made = Actions.menu(for: playlist)
            for item in made.items {
                made.removeItem(item)
                menu.addItem(item)
            }
            return
        }
        if case .custom(let page) = node?.page, let eject = Self.ejecting(page) {
            menu.addItem(ActionItem("Eject", Icon.eject, handler: eject))
            menu.addItem(.separator())
        }
        let rest = NSMenu.brief(arranging(node))
        for item in rest.items {
            rest.removeItem(item)
            menu.addItem(item)
        }
    }

    /// Puts out the device or disc of a page, if it is one that can be.
    private static func ejecting(_ page: CustomPage) -> (() -> Void)? {
        if Places.devices.contains(page) { return Extensions.shared.canEject(page) ? { Extensions.shared.ask("devices.eject", ["page": page.id]) } : nil }
        return Places.discs.contains(page) ? { Discs.shared.eject(page.id) } : nil
    }

    private func arranging(_ node: Node?) -> [NSMenuItem] {
        let customise = ActionItem("Customise Sidebar…", Icon.customise) { SidebarLayout.customise() }
        let layout = SidebarLayout.read()
        // Several devices are one entry of the layout.
        var id = node?.id ?? ""
        if case .custom(let page) = node?.page {
            id = Places.explore == page ? "explore" : Places.devices.contains(page) ? "devices" : page.colourful == "dvd" ? "dvd" : "cd"
        }
        guard let node, node.isArranged, let (all, place) = SidebarLayout.siblings(of: id, in: layout) else { return [customise] }
        func item(_ title: String, _ name: String, _ edit: String, _ can: Bool, of other: String? = nil) -> NSMenuItem {
            let made = ActionItem(title, name) {
                guard let new = SidebarLayout.edit(layout, other ?? id, edit) else { return }
                SidebarLayout.keep(new)
                Actions.undoable("Arrange Sidebar", back: { SidebarLayout.keep(layout) }, again: { SidebarLayout.keep(new) })
            }
            made.isEnabled = can
            return made
        }
        let group = SidebarLayout.parent(of: id, in: layout)
        let hides = node.children.isEmpty
            ? [item("Hide from Sidebar", Icon.hide, "hide", true)] + (group.isEmpty ? [] : [item("Hide Whole Section", Icon.hide, "hide", true, of: group)])
            : [item("Hide Whole Section", Icon.hide, "hide", true)]
        let moves = [item("Move to Top", Icon.top, "top", place > 0), item("Move Up", Icon.up, "up", place > 0),
                     item("Move Down", Icon.down, "down", place < all.count - 1), item("Move to Bottom", Icon.bottom, "bottom", place < all.count - 1)]
        return [submenu("Move", Icon.move, moves)] + hides + [.separator(), customise]
    }
}

/// A click on a heading that can be folded folds it, wherever it lands.
final class SidebarOutline: NSOutlineView {
    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, let node = item(atRow: row), delegate?.outlineView?(self, shouldSelectItem: node) == false, delegate?.outlineView?(self, shouldCollapseItem: node) == true {
            if isItemExpanded(node) { animator().collapseItem(node) } else { animator().expandItem(node) }
            return
        }
        super.mouseDown(with: event)
    }
}
