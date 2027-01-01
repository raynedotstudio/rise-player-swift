import AppKit

enum CardLayout: Int { case vertical, horizontal, flow }
enum CardSize: String, CaseIterable { case small = "Small", medium = "Medium", large = "Large" }

/// What a card can say of what it stands for, by the names the choices are kept under.
enum CardDetail: String {
    case art = "Art", thumbnail = "Thumbnail", title = "Title", tracks = "TrackCount", runtime = "Runtime", year = "Year", rating = "Rating", duration = "Duration", logo = "Logo"
}

/// How a page is sorted, grouped, filtered and shown, with the menus that change it. All but the filter is
/// kept for the next time, unless the listener has that turned off.
@MainActor
final class Arrangement {
    typealias Choice = (by: String, title: String)

    let name: String
    let section: Section?
    let sorts: [Choice]
    let groups: [(by: GroupBy, title: String)]
    let details: [(detail: CardDetail, title: String)]
    /// Songs are a list and nothing else.
    var hasLayouts: Bool { !details.isEmpty }

    private(set) var sort: Sort
    private(set) var group: GroupBy
    private(set) var groupsDescend: Bool
    private(set) var layout: CardLayout
    private weak var layouts: LayoutSwitch?
    private(set) var size: CardSize
    private(set) var shown: Set<CardDetail>
    private(set) var showsFlowPage: Bool
    private(set) var filter = Scope.Filter()
    private(set) var onlyFavourites = false

    /// What the page has to filter by, which it tells when it has read its entries.
    var choices = Catalog.Choices(genres: [], decades: [], hasRatings: false)
    /// Other entries, or another order.
    var changed: () -> Void = {}
    /// The same entries, shown another way.
    var looksChanged: () -> Void = {}

    static func of(_ section: Section) -> Arrangement {
        switch section {
        case .songs:
            Arrangement("Songs", section, [("title", "Title"), ("album", "Album"), ("artist", "Main Artist"), ("genre", "Genre"), ("year", "Release Year"), ("created", "Date Added"), ("length", "Length")])
        case .albums:
            Arrangement("Albums", section, [("title", "Title"), ("artist", "Main Artist"), ("genre", "Genre"), ("trackCount", "Number of Tracks"), ("year", "Release Year"), ("created", "Date Added")],
                        [(.art, "Album Art"), (.title, "Title"), (.tracks, "Number of Tracks"), (.runtime, "Runtime"), (.year, "Release Year"), (.rating, "Rating")], usual: [.art, .title])
        case .artists:
            Arrangement("Artists", section, [("title", "Name"), ("trackCount", "Number of Tracks")],
                        [(.art, "Artist Art"), (.title, "Title"), (.logo, "Artist Logo"), (.tracks, "Number of Tracks")], usual: [.art, .title, .tracks])
        case .videos:
            Arrangement("Videos", section, [("title", "Name"), ("created", "Date Created"), ("modified", "Date Modified"), ("length", "Length")],
                        [(.thumbnail, "Thumbnail"), (.title, "Title"), (.duration, "Duration")], usual: [.thumbnail, .title, .duration], size: .small)
        }
    }

    static func home() -> Arrangement {
        Arrangement("Home", nil, [("recent", "Recent"), ("title", "Title"), ("artist", "Artist")], [(.art, "Album Art"), (.title, "Title")], usual: [.art, .title])
    }

    static func playlists() -> Arrangement {
        Arrangement("Playlists", nil, [("title", "Name"), ("trackCount", "Number of Tracks")], [(.art, "Picture"), (.title, "Title"), (.tracks, "Number of Tracks"), (.runtime, "Runtime")], usual: [.art, .title, .tracks])
    }

    private init(_ name: String, _ section: Section?, _ sorts: [Choice], _ details: [(CardDetail, String)] = [], usual: Set<CardDetail> = [], size: CardSize = .medium) {
        self.name = name
        self.section = section
        self.sorts = sorts
        self.details = details.map { (detail: $0.0, title: $0.1) }
        var groups: [(by: GroupBy, title: String)] = [(.none, "None")]
        if name != "Home" {
            for sort in sorts {
                guard let by = GroupBy(rawValue: sort.by) else { continue }
                groups.append((by, sort.title))
                if by == .year { groups.append((.decade, "Decade")) }
            }
        }
        self.groups = groups
        let kept = Kept(name)
        let by = kept.word("Sort") ?? sorts[0].by
        sort = Sort(by: sorts.contains { $0.by == by } ? by : sorts[0].by, descending: kept.bool("Descending", false))
        // Songs begin with a heading for every letter, as on Windows.
        let first: GroupBy = name == "Songs" ? .title : .none
        let wanted = kept.word("Group").flatMap(GroupBy.init) ?? first
        group = groups.contains { $0.by == wanted } || wanted == .source ? wanted : .none
        groupsDescend = kept.bool("GroupDescending", false)
        layout = kept.bool("Flow", false) ? .flow : kept.bool("Rows", false) ? .horizontal : .vertical
        self.size = kept.text("Size").flatMap(CardSize.init) ?? size
        shown = Set(details.map(\.0).filter { kept.bool($0.rawValue, usual.contains($0)) })
        showsFlowPage = kept.bool("FlowPage", false)
    }

    /// The choices the core keeps, and for as long as the app runs those it does not.
    @MainActor
    private struct Kept {
        static var session: [String: String] = [:]
        let page: String
        init(_ page: String) { self.page = page + "." }

        func text(_ name: String) -> String? { Settings.shared.view(page + name) ?? Self.session[page + name] }
        func bool(_ name: String, _ usual: Bool) -> Bool { text(name).map { $0 == "True" } ?? usual }
        func word(_ name: String) -> String? { text(name).map { $0.prefix(1).lowercased() + $0.dropFirst() } }

        func keep(_ name: String, _ value: String) {
            Self.session[page + name] = value
            Settings.shared.keep(view: page + name, value)
        }
        func keep(_ name: String, _ value: Bool) { keep(name, value ? "True" : "False") }
        func keep(word name: String, _ value: String) { keep(name, value.prefix(1).uppercased() + value.dropFirst()) }
    }

    // MARK: What the core is asked for

    /// The services the library has songs of, with the name the core has for each.
    var services: [(source: String, title: String)] { Library.shared.services }

    /// Whose songs show. Every page has the same, and all of them when there is nothing to tell apart.
    var source: String? {
        let chosen = Settings.shared.int("Library.SourceFilter")
        let names = ["all", "local", "streaming", "appleMusic", "spotify"]
        guard !services.isEmpty, names.indices.contains(chosen) else { return nil }
        let answer = (try? Core.call("library.sourceFilter", ["chosen": names[chosen], "services": services.map(\.source)])).flatMap(Core.object) as? String
        return answer == "all" ? nil : answer
    }

    var scope: Scope {
        var filter = filter
        if onlyFavourites { filter.among = Playlists.favouritePaths() }
        return Scope(source: source, filter: filter)
    }

    var isFiltered: Bool { onlyFavourites || filter != Scope.Filter() || source != nil }

    func clearFilter() {
        filter = Scope.Filter()
        onlyFavourites = false
        if source != nil { Settings.shared.set("Library.SourceFilter", 0) }
        changed()
    }

    // MARK: Changing it

    func choose(sort by: String? = nil, descending: Bool? = nil) {
        let before = sort
        sort = Sort(by: by ?? sort.by, descending: descending ?? sort.descending)
        if section != nil { (group, groupsDescend) = Groups.afterSort(group, groupsDescend, before: before, after: sort) }
        let kept = Kept(name)
        kept.keep(word: "Sort", sort.by)
        kept.keep("Descending", sort.descending)
        keepGroup()
        changed()
    }

    func choose(group by: GroupBy) {
        group = by
        if section != nil { groupsDescend = Groups.startsDescending(by, sort) }
        keepGroup()
        changed()
    }

    func choose(groupsDescend down: Bool) {
        groupsDescend = down
        keepGroup()
        changed()
    }

    private func keepGroup() {
        let kept = Kept(name)
        kept.keep(word: "Group", group.rawValue)
        kept.keep("GroupDescending", groupsDescend)
    }

    func choose(layout new: CardLayout) {
        guard new != layout else { return }
        layout = new
        let kept = Kept(name)
        kept.keep("Rows", new == .horizontal)
        kept.keep("Flow", new == .flow)
        // The menu bar changes it too.
        layouts?.refresh()
        looksChanged()
    }

    func choose(size new: CardSize) {
        guard new != size else { return }
        size = new
        Kept(name).keep("Size", new.rawValue)
        looksChanged()
    }

    private func size(after steps: Int) -> CardSize? {
        let all = CardSize.allCases, place = (all.firstIndex(of: size) ?? 1) + steps
        return hasLayouts && all.indices.contains(place) ? all[place] : nil
    }

    func canZoom(_ steps: Int) -> Bool { size(after: steps) != nil }

    func zoom(_ steps: Int) -> Bool {
        guard let new = size(after: steps) else { return false }
        choose(size: new)
        return true
    }

    func toggle(_ detail: CardDetail) {
        var new = shown
        if new.remove(detail) == nil { new.insert(detail) }
        // A card with neither a picture nor a name would be no card.
        guard !new.isDisjoint(with: [.art, .thumbnail, .title]) else { return NSSound.beep() }
        shown = new
        Kept(name).keep(detail.rawValue, new.contains(detail))
        looksChanged()
    }

    func toggleFlowPage() {
        showsFlowPage.toggle()
        Kept(name).keep("FlowPage", showsFlowPage)
        looksChanged()
    }

    private func set(_ change: (inout Scope.Filter) -> Void) {
        change(&filter)
        changed()
    }

    // MARK: Menus

    var sortTitle: String { sorts.first { $0.by == sort.by }?.title ?? "" }

    func sortItems() -> [NSMenuItem] {
        sorts.map { by, title in ActionItem(title, on: by == sort.by) { self.choose(sort: by) } } + [
            .separator(), ActionItem("Ascending", on: !sort.descending) { self.choose(descending: false) },
            ActionItem("Descending", on: sort.descending) { self.choose(descending: true) },
        ]
    }

    func groupItems() -> [NSMenuItem] {
        var offered = groups
        if !services.isEmpty, section != nil, section != .videos { offered.append((.source, "Source")) }
        return offered.map { by, title in ActionItem(title, on: by == group) { self.choose(group: by) } } + (group == .none ? [] : [
            .separator(), ActionItem("Ascending", on: !groupsDescend) { self.choose(groupsDescend: false) },
            ActionItem("Descending", on: groupsDescend) { self.choose(groupsDescend: true) },
        ])
    }

    var hasGroups: Bool { groups.count > 1 }

    func filterItems() -> [NSMenuItem] {
        guard let section else { return [] }
        let usual = Groups.usual(section)
        var items: [NSMenuItem] = []
        if !services.isEmpty, section != .videos {
            let now = source
            let sources: [(Int, String?, String)] = [(0, nil, "All"), (1, "local", "On This Mac")]
                + services.map { ($0.source == "spotify" ? 4 : 3, $0.source, $0.title) }
            items.append(submenu("Source", nil, sources.map { number, source, title in
                let item = ActionItem(title, on: source == now) { Settings.shared.set("Library.SourceFilter", number); self.changed() }
                return number > 2 ? item.logo(source ?? "") : item
            }))
        }
        if section != .videos {
            items += [ActionItem("Favourites", on: onlyFavourites) { self.onlyFavourites.toggle(); self.changed() }, .separator()]
        }
        func menu<T: Equatable>(_ title: String, _ now: T?, _ all: [(String, T)], _ choose: @escaping (T?) -> Void) {
            guard !all.isEmpty else { return }
            let item = submenu(title, nil, [ActionItem("Any", on: now == nil) { choose(nil) }, .separator()] + all.map { name, value in
                ActionItem(name, on: now == value) { choose(value) }
            })
            if now != nil { item.state = .on }
            items.append(item)
        }
        menu("Genre", filter.genre, choices.genres.map { ($0, $0) }) { value in self.set { $0.genre = value } }
        menu("Decade", filter.decade, choices.decades.map { ("\($0)s", $0) }) { value in self.set { $0.decade = value } }
        menu("Date Added", filter.addedDays, usual.days.map { ($0 >= 365 ? "Last Year" : "Last \($0) Days", $0) }) { value in self.set { $0.addedDays = value } }
        if choices.hasRatings {
            menu("Rating", filter.minRating, usual.ratings.map { ($0 == 5 ? "5 Stars" : "\($0) Stars and Up", $0) }) { value in self.set { $0.minRating = value } }
        }
        let lengths = usual.lengths
        menu("Length", lengths.firstIndex { $0.from == filter.from && $0.to == filter.to && (filter.from != nil || filter.to != nil) }, lengths.enumerated().map { ($1.title, $0) }) { place in
            self.set { $0.from = place.flatMap { lengths[$0].from }; $0.to = place.flatMap { lengths[$0].to } }
        }
        let clear = ActionItem("Clear Filters") { self.clearFilter() }
        clear.isEnabled = isFiltered
        return items + [.separator(), clear]
    }

    /// What the filter button says: what is chosen, or how much when that would be long.
    var filterTitle: String {
        guard let section else { return "None" }
        var parts: [String] = []
        if let source { parts.append(source == "local" ? "On This Mac" : services.first { $0.source == source }?.title ?? "") }
        if onlyFavourites { parts.append("Favourites") }
        if let genre = filter.genre { parts.append(genre) }
        if let decade = filter.decade { parts.append("\(decade)s") }
        if let days = filter.addedDays { parts.append(days >= 365 ? "Last Year" : "Last \(days) Days") }
        if let stars = filter.minRating { parts.append(stars == 5 ? "5 Stars" : "\(stars) Stars and Up") }
        if filter.from != nil || filter.to != nil {
            parts.append(Groups.lengths(section).first { $0.from == filter.from && $0.to == filter.to }?.title ?? "Length")
        }
        return parts.isEmpty ? "None" : parts.count < 3 ? parts.joined(separator: ", ") : "\(parts.count) Filters"
    }

    /// The same choices for the View menu.
    func viewItems() -> [NSMenuItem] {
        let names: [(CardLayout, String, String)] = [(.vertical, "as Vertical Tiles", "square.grid.2x2"), (.horizontal, "as Horizontal Tiles", "rectangle.grid.1x2"), (.flow, "as Cover Flow", "square.stack.3d.down.right")]
        let layouts = names.enumerated().map { place, choice in
            let item = ActionItem(choice.1, choice.2, on: hasLayouts && layout == choice.0) { self.choose(layout: choice.0) }
            item.keyEquivalent = String(place + 1)
            item.keyEquivalentModifierMask = [.command, .control]
            return item.enabled(hasLayouts)
        }
        return layouts + [
            submenu("Card Size", nil, CardSize.allCases.map { size in ActionItem(size.rawValue, on: size == self.size) { self.choose(size: size) } }).enabled(hasLayouts),
            submenu("Show on Cards", nil, details.map { detail, title in ActionItem(title, on: shown.contains(detail)) { self.toggle(detail) } }).enabled(hasLayouts),
            ActionItem("Page Below the Covers", on: hasLayouts && showsFlowPage) { self.toggleFlowPage() }.enabled(hasLayouts && layout == .flow),
            .separator(), submenu("Sort By", nil, sortItems()),
            submenu("Group By", nil, groupItems()).enabled(hasGroups), submenu("Filter By", nil, filterItems()).enabled(section != nil),
        ]
    }

    // MARK: Buttons

    /// Sort, filter and view, for the row at the top of the page.
    func buttons() -> [NSView] {
        var made: [NSView] = []
        let sorting = PullButton("arrow.up.arrow.down", "Sort and group") { [unowned self] in
            hasGroups ? sortItems() + [.separator(), submenu("Group By", nil, groupItems())] : sortItems()
        }
        sorting.words = { [unowned self] in "Sort By: \(sortTitle)" }
        made.append(sorting)
        if section != nil {
            let filtering = PullButton("line.3.horizontal.decrease", "Filter") { [unowned self] in filterItems() }
            filtering.words = { [unowned self] in isFiltered ? filterTitle : "Filter" }
            made.append(filtering)
        }
        if hasLayouts {
            weak var anchor: NSButton?
            let button = commandButton("View", "slider.horizontal.3") { [unowned self] in
                guard let anchor else { return }
                let popover = NSPopover()
                popover.behavior = .transient
                popover.contentViewController = ViewOptions(self)
                popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            }
            anchor = button
            button.toolTip = "View options"
            button.setAccessibilityLabel("View options")
            made.append(button)
        }
        if hasLayouts {
            let switching = LayoutSwitch(self)
            layouts = switching
            made.append(switching)
        }
        return made
    }
}

/// A button that opens a menu, made anew each time, and says what is chosen in it.
final class PullButton: NSButton {
    private var items: () -> [NSMenuItem] = { [] }
    var words: () -> String = { "" } { didSet { refresh() } }

    convenience init(_ name: String, _ help: String, _ items: @escaping () -> [NSMenuItem]) {
        self.init(frame: .zero)
        self.items = items
        bezelStyle = .push
        controlSize = .large
        imagePosition = .imageLeading
        imageHugsTitle = true
        image = symbol(name, 12, .medium)
        toolTip = help
        target = self
        action = #selector(open)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    func refresh() {
        title = " " + words()
        setAccessibilityLabel(words())
    }

    @objc private func open() { NSMenu(items()).drop(from: self) }
}

/// Tiles, rows or Cover Flow.
final class LayoutSwitch: NSSegmentedControl {
    private unowned let arrangement: Arrangement

    init(_ arrangement: Arrangement) {
        self.arrangement = arrangement
        super.init(frame: .zero)
        let choices = [("square.grid.2x2", "Vertical tiles"), ("rectangle.grid.1x2", "Horizontal tiles"), ("square.stack.3d.down.right", "Cover Flow")]
        segmentCount = choices.count
        trackingMode = .selectOne
        controlSize = .large
        for (place, (name, help)) in choices.enumerated() {
            let picture = symbol(name, 12, .medium)
            picture.accessibilityDescription = help
            setImage(picture, forSegment: place)
            setToolTip(help, forSegment: place)
            setWidth(34, forSegment: place)
        }
        target = self
        action = #selector(pick)
        setAccessibilityLabel("Layout")
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }
    func refresh() { selectedSegment = arrangement.layout.rawValue }
    @objc private func pick() { arrangement.choose(layout: CardLayout(rawValue: selectedSegment) ?? .vertical) }
}

/// How cards are shown, from the View button of a page.
final class ViewOptions: NSViewController {
    private let arrangement: Arrangement
    private var boxes: [(CardDetail, NSButton)] = []

    init(_ arrangement: Arrangement) {
        self.arrangement = arrangement
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let size = NSSlider(value: Double(CardSize.allCases.firstIndex(of: arrangement.size) ?? 1), minValue: 0, maxValue: 2, target: self, action: #selector(pickSize(_:)))
        size.numberOfTickMarks = 3
        size.allowsTickMarkValuesOnly = true
        size.setAccessibilityLabel("Card size")
        size.toolTip = "Card size"
        size.size(130, nil)
        let small = NSImageView(image: symbol("square.fill", 9)), large = NSImageView(image: symbol("square.fill", 16))
        for picture in [small, large] { picture.contentTintColor = .secondaryLabelColor }
        boxes = arrangement.details.enumerated().map { place, choice in
            let box = NSButton(checkboxWithTitle: choice.title.prefix(1) + choice.title.dropFirst().lowercased(), target: self, action: #selector(tick(_:)))
            box.tag = place
            box.state = arrangement.shown.contains(choice.detail) ? .on : .off
            return (choice.detail, box)
        }
        let below = NSButton(checkboxWithTitle: "Page below the covers", target: self, action: #selector(tickFlowPage))
        below.state = arrangement.showsFlowPage ? .on : .off
        below.isEnabled = arrangement.layout == .flow
        let column = stack(.vertical, 8, [stack(.horizontal, 8, [small, size, large]), label("Show on cards", 11, .semibold, .secondaryLabelColor)] + boxes.map(\.1) + [below])
        column.setCustomSpacing(14, after: column.arrangedSubviews[0])
        if let last = boxes.last?.1 { column.setCustomSpacing(14, after: last) }
        view = NSView()
        view.add(column)
        column.fill(view, 16)
    }

    @objc private func pickSize(_ sender: NSSlider) { arrangement.choose(size: CardSize.allCases[min(max(sender.integerValue, 0), 2)]) }

    @objc private func tick(_ sender: NSButton) {
        arrangement.toggle(arrangement.details[sender.tag].detail)
        for (detail, box) in boxes { box.state = arrangement.shown.contains(detail) ? .on : .off }
    }

    @objc private func tickFlowPage() { arrangement.toggleFlowPage() }
}
