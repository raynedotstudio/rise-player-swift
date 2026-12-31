import AppKit

/// Which services Explore shows, and what was read of them.
@MainActor
final class ExploreSource {
    static let shared = ExploreSource()

    struct Chip: Decodable, Hashable { var id: String; var name: String }

    struct Feed: Decodable {
        var provider: Service
        var sections: [OnlineSection]
        var isPersonalized = false
        var notice: String?
        var chips: [Chip] = []
        /// What to say of the place, for concerts.
        var note: String?

        enum CodingKeys: CodingKey { case provider, sections, isPersonalized, notice, chips }
    }

    struct Tab: Hashable {
        var id: String
        var chip = ""
        var title: String
    }

    private struct Kept { var feed: Feed; var at: Date?; var place: String? }

    private(set) var signedIn: [Service] = []
    private(set) var shown: [Service] = []
    private var kept: [Tab: Kept] = [:]
    /// Chosen on the page. Until then it is the one of the settings.
    private var chosen: Service??

    static let changed = Notification.Name("RiseExploreChanged")

    /// Reads who is signed in, away from the main thread, as the keychain can take its time.
    func read() async {
        let open = Streaming.isOn
        let found = await Task.detached { open ? Streaming.shared.services : [] }.value
        use(found)
    }

    func use(_ found: [Service]) {
        let setting = chosen ?? Service(rawValue: Self.setting)
        let args: JSON = ["chosen": setting?.rawValue ?? NSNull(), "signedIn": found.map(\.rawValue)]
        let show = (try? Core.call("streaming.servicesToShow", args)).flatMap { try? Core.decode([Service].self, $0) } ?? found
        guard found != signedIn || show != shown else { return }
        if show != shown { kept = [:] }
        signedIn = found
        shown = show
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// The setting names a service with a capital, and `Together` is both.
    private static var setting: String {
        let name = Settings.shared.string("Streaming.Explore")
        return name.prefix(1).lowercased() + name.dropFirst()
    }

    func show(_ service: Service?) {
        chosen = .some(service)
        use(signedIn)
    }

    func followSetting() {
        chosen = nil
        use(signedIn)
    }

    var tabs: [Tab] {
        let ids = (try? Core.call("streaming.exploreTabs", ["shown": shown.map(\.rawValue)])).flatMap { try? Core.decode([String].self, $0) } ?? []
        var chips: [Tab] = []
        let tabs = ids.map { id -> Tab in
            let tab = Tab(id: id, title: ["listenNow": "Listen Now", "new": "New", "radio": "Radio", "concerts": "Concerts"][id] ?? "All")
            if id == "home" || id == "together", let home = kept[tab]?.feed {
                chips = home.chips.map { Tab(id: "home", chip: $0.id, title: $0.name.isEmpty ? ($0.id == Self.fitness ? "Fitness" : "Wrapped") : $0.name) }
            }
            return tab
        }
        return tabs + chips
    }

    private static let fitness = "spotify:page:0JQ5DAqbMKFJ6dHNHTv6Mx"
    static let titles: JSON = ["featured": "Featured", "liveRadio": "Live radio", "radioEpisodes": "Radio episodes", "yourStation": "Made for you"]
    static var country: String { Locale.current.region?.identifier.lowercased() ?? "us" }

    func keptFeed(_ tab: Tab) -> Feed? { kept[tab]?.feed }

    func isFresh(_ tab: Tab) -> Bool {
        guard let at = kept[tab]?.at, tab.id != "concerts" || kept[tab]?.place == ConcertPlace.key else { return false }
        return (try? Core.call("streaming.isFresh", ["ageMs": Int(-at.timeIntervalSinceNow * 1000)])).flatMap(Core.object) as? Bool ?? false
    }

    func load(_ tab: Tab) async -> Feed? {
        let before = shown, place = ConcertPlace.key
        let feed = tab.id == "concerts" ? await Concerts.feed() : await home(tab)
        guard let feed, before == shown else { return nil }
        // One that came back empty, or without a part, is read again the next time.
        kept[tab] = Kept(feed: feed, at: feed.sections.isEmpty || feed.notice == "partMissing" ? nil : Date(), place: place)
        return feed
    }

    private func home(_ tab: Tab) async -> Feed? {
        let service = tab.id == "home" ? Service.spotify : .appleMusic
        return await Streaming.shared.ask(Feed.self, "home", ["provider": service.rawValue, "tab": tab.id, "country": Self.country, "titles": Self.titles, "chip": tab.chip])
    }

    static func words(_ feed: Feed) -> String? {
        switch (feed.provider, feed.notice) {
        case (_, nil): feed.note
        case (let service, "partMissing"): "\(service.name) couldn’t be loaded, so its part is missing. Check your connection, then refresh."
        case (_, "libraryEmpty"): "Nothing here yet. Music you save on your service shows up here."
        case (_, "unavailable"): "This page couldn’t be loaded. Check your connection, then refresh."
        case (.appleMusic, "signIn"): "Sign in to Apple Music to see picks made for you."
        case (.appleMusic, "sessionExpired"): "Your Apple Music session has expired. Sign in again to see picks made for you."
        case (.appleMusic, _): "Apple Music has no picks for you yet, so here is what everyone is playing."
        case (.spotify, "signIn"): "Sign in to Spotify to see your Home."
        case (.spotify, "sessionExpired"): "Your Spotify session has expired. Sign in again to see your Home."
        case (.spotify, _): "Spotify has no picks for you yet, so here is what everyone is playing."
        }
    }
}

/// What is new, on air and on stage at the services the listener is signed in to.
final class ExplorePage: ShelvesPage {
    private let source = ExploreSource.shared
    private let tabs = NSSegmentedControl()
    private var services: NSButton!
    private var place: NSButton!
    private var refresh: NSButton!
    private let notice = label("", 12, .regular, .secondaryLabelColor)
    private var signIn: NSButton!
    private var shown: [ExploreSource.Tab] = []
    private static var open = ""
    private var tab: ExploreSource.Tab? { shown.first { $0.title == Self.open } ?? shown.first }
    private var turn = 0
    private var isReadingAhead = false
    private var seen: [Any] = []
    private var hasRead = false

    static let page = CustomPage(id: "explore", title: "Explore", symbol: "safari", colourful: "explore") { ExplorePage(nibName: nil, bundle: nil) }

    override func loadView() {
        services = commandButton("Services", "square.stack.3d.up") { [weak self] in self?.chooseService() }
        place = commandButton("Choose City…", "location") { [weak self] in self.map { CityPicker.show(from: $0.place) } }
        refresh = commandButton("Refresh", "arrow.clockwise") { [weak self] in self?.load(again: true) }
        signIn = commandButton("Sign In…", "person.crop.circle") { StreamingAccounts.show() }
        tabs.segmentStyle = .automatic
        tabs.trackingMode = .selectOne
        tabs.controlSize = .large
        tabs.target = self
        tabs.action = #selector(chooseTab)
        tabs.setAccessibilityLabel("Parts of Explore")
        tabs.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        let header = pageHeader("Explore", [tabs])
        let buttons = stack(.horizontal, 8, [signIn, place, services, refresh])
        buttons.detachesHiddenViews = true
        notice.lineBreakMode = .byTruncatingTail
        header.add(buttons, notice)
        activate(buttons.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -24), buttons.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
                 notice.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 26), notice.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -24),
                 notice.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -4))
        setHeader(header, height: 124)
        super.loadView()
        let center = NotificationCenter.default
        for name in [ExploreSource.changed, ConcertPlace.changed] {
            seen.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } })
        }
        display()
    }

    deinit { seen.forEach(NotificationCenter.default.removeObserver) }

    override func reload() {
        guard !hasRead else { return }
        hasRead = true
        Task {
            await source.read()
            follow()
        }
    }

    private func follow() {
        guard hasRead else { return }
        display()
        load()
    }

    /// The controls, for the services and tabs there are now.
    private func display() {
        shown = source.tabs
        let isOut = source.shown.isEmpty
        tabs.isHidden = isOut || shown.count < 2
        refresh.isHidden = isOut
        services.isHidden = source.signedIn.count < 2
        services.title = " " + (source.shown.count > 1 ? "Everything Together" : source.shown.first?.name ?? "Services")
        place.isHidden = isOut || tab?.id != "concerts"
        place.title = " " + ConcertPlace.name
        signIn.isHidden = true
        tabs.segmentCount = shown.count
        for (index, tab) in shown.enumerated() {
            tabs.setLabel(tab.title, forSegment: index)
            tabs.setSelected(tab == self.tab, forSegment: index)
        }
        if isOut {
            notice.stringValue = ""
            isWorking = false
            if hasRead { show([], empty: signedOut()) }
        }
    }

    private func signedOut() -> NSView {
        guard Streaming.isOn else { return EmptyView("wifi.slash", "Streaming is turned off", "Turn it on in Settings to see new releases, radio and picks made for you.") }
        return EmptyView("safari", "Sign in to explore", "Connect Apple Music or Spotify to see new releases, radio and picks made for you.",
                         button: commandButton("Sign In…", "person.crop.circle", primary: true) { StreamingAccounts.show() })
    }

    @objc private func chooseTab() {
        guard shown.indices.contains(tabs.selectedSegment) else { return }
        Self.open = shown[tabs.selectedSegment].title
        offset = 0
        display()
        load()
    }

    private func chooseService() {
        let source = source
        var items = [ActionItem("Everything Together", "square.stack.3d.up", on: source.shown.count > 1) { source.show(nil) }]
        items += source.signedIn.map { service in ActionItem(service.name, service.symbol, on: source.shown == [service]) { source.show(service) } }
        NSMenu(items).drop(from: services)
    }

    private func load(again: Bool = false) {
        guard let tab else { return }
        turn += 1
        let turn = turn
        let kept = source.keptFeed(tab)
        if let kept { show(kept) } else { show([], empty: nil) }
        if !again, kept != nil, source.isFresh(tab) {
            isWorking = false
            return
        }
        isWorking = kept == nil || again
        if again || kept == nil { notice.stringValue = "" }
        Task {
            let feed = await source.load(tab)
            guard turn == self.turn else { return }
            isWorking = false
            if let feed {
                display()
                show(feed)
            } else if kept == nil {
                show([], empty: failed())
            }
            await readAhead()
        }
    }

    private func failed() -> NSView {
        EmptyView("wifi.slash", "Couldn’t load this page", OnlinePlayback.unreachable,
                  button: commandButton("Try Again", "arrow.clockwise", primary: true) { [weak self] in self?.load(again: true) })
    }

    private func show(_ feed: ExploreSource.Feed) {
        let words = ExploreSource.words(feed)
        notice.stringValue = words ?? ""
        notice.toolTip = words
        signIn.isHidden = !["signIn", "sessionExpired"].contains(feed.notice ?? "")
        show(feed.sections.map { OnlineShelf($0) }, empty: EmptyView("safari", "Nothing here", words ?? "There is nothing to show here right now."))
    }

    /// The other tabs, one at a time, so that they are there when they are opened.
    private func readAhead() async {
        guard !isReadingAhead else { return }
        isReadingAhead = true
        defer { isReadingAhead = false }
        for tab in shown where !source.isFresh(tab) {
            guard view.window != nil, Streaming.isOnline else { return }
            _ = await source.load(tab)
        }
    }
}
