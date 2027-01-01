import AppKit
import CoreLocation

struct UpcomingConcert: Decodable {
    var id: String
    var url: String
    var city: String
    var details: String
    /// In UTC, as `2027-05-21T18:00:00Z`.
    var startsAt: String?
    var timeZone: String?
}

struct LocalConcert: Decodable {
    var id: String
    var url: String
    var artist: String
    var artworkUrl: String?
    var city: String
    var venue: String
    /// In UTC, as `2027-05-21T18:00:00Z`.
    var startsAt: String?
    var timeZone: String?

    var item: OnlineItem {
        let line = [ConcertPage.day(startsAt, timeZone), venue, city].filter { !$0.isEmpty }.joined(separator: " · ")
        return OnlineItem(id: id, title: artist, subtitle: line, artworkUrl: artworkUrl, externalUrl: url, previewUrl: nil, duration: 0, trackCount: 0, year: 0, kind: .concert,
                          provider: .appleMusic, album: "")
    }
}

/// Where concerts are looked for: in a city that was chosen, or near the listener once they ask for that.
@MainActor
enum ConcertPlace {
    struct City: Decodable {
        var country: String
        var name: String
        var latitude: Double
        var longitude: Double
        var key: String { "\(country):\(name)" }
    }

    static let changed = Notification.Name("RiseConcertPlaceChanged")
    static let cities: [City] = (try? Core.call("desktop.place.cities")).flatMap { try? Core.decode([City].self, $0) } ?? []
    private static var near: String?
    private static var asker: Asker?
    private static var accountCountry: String?

    static var city: City? {
        let key = Settings.shared.string("Streaming.ConcertCity")
        return key.isEmpty ? nil : cities.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }
    }

    /// Tells one place from another.
    static var key: String { city?.key ?? near ?? "" }
    static var name: String { city?.name ?? (near == nil ? "Choose City…" : "Near Me") }

    static func choose(_ city: City) {
        Settings.shared.set("Streaming.ConcertCity", city.key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The area of the city chosen, or the one the listener let macOS tell.
    static var area: String? {
        guard let city else { return near }
        return (try? Core.call("desktop.place.areaOf", ["latitude": city.latitude, "longitude": city.longitude])).flatMap(Core.object) as? String
    }

    private static var hasLooked = false

    /// Once the listener let macOS tell where they are, it is asked again each time the app is used, without a question.
    static func look() async {
        guard city == nil, near == nil, !hasLooked, [.authorizedAlways, .authorized].contains(CLLocationManager().authorizationStatus) else { return }
        hasLooked = true
        near = await Task.detached { (try? Core.call("desktop.place.here")).flatMap(Core.object) as? String }.value
    }

    static func country() async -> String {
        if let city { return city.country }
        if let here = (try? Core.call("desktop.place.countryOfClock")).flatMap(Core.object) as? String { return here }
        if let accountCountry { return accountCountry }
        accountCountry = await Streaming.shared.ask(String.self, "concertCountry", ["country": ExploreSource.country])
        return accountCountry ?? ExploreSource.country
    }

    /// Asks macOS where this Mac is. Only from a click.
    static func useLocation() {
        let asker = Asker()
        self.asker = asker
        asker.ask { isAllowed in
            self.asker = nil
            guard isAllowed else { return refused() }
            Task {
                let found = await Task.detached { (try? Core.call("desktop.place.here")).flatMap(Core.object) as? String }.value
                guard let found else { return Notices.show("Couldn’t find where you are", "Choose a city instead.", symbol: "location.slash") }
                near = found
                Settings.shared.set("Streaming.ConcertCity", "")
                NotificationCenter.default.post(name: changed, object: nil)
            }
        }
    }

    private static func refused() {
        Notices.show("Location is off", "macOS isn’t sharing your location with Rise Player. Choose a city to see what’s on nearby.", symbol: "location.slash", action: "Location Settings") {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices").map { _ = NSWorkspace.shared.open($0) }
        }
    }

    private final class Asker: NSObject, CLLocationManagerDelegate {
        private let manager = CLLocationManager()
        private var tell: ((Bool) -> Void)?

        func ask(_ tell: @escaping (Bool) -> Void) {
            self.tell = tell
            // It tells at once how things are, and again once the listener has answered.
            manager.delegate = self
        }

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case let status:
                tell?(status == .authorizedAlways || status == .authorized)
                tell = nil
            }
        }
    }
}

@MainActor
enum Concerts {
    private struct Page: Decodable {
        struct Shelf: Decodable { var title: String; var concerts: [LocalConcert] }
        var nearby: [Shelf]
        var feed: ExploreSource.Feed?
        var lacksCity: Bool
    }

    static func feed() async -> ExploreSource.Feed? {
        await ConcertPlace.look()
        let city = ConcertPlace.city?.name
        let args: JSON = ["place": ConcertPlace.area ?? NSNull(), "city": city ?? NSNull(), "country": await ConcertPlace.country(), "titles": ExploreSource.titles]
        guard let page = await Streaming.shared.ask(Page.self, "concertsPage", args) else { return nil }
        let shelves = page.nearby.map { OnlineSection(title: $0.title, subtitle: nil, layout: "horizontalCards", items: $0.concerts.map(\.item), cardSize: "medium") }
        var feed = page.feed ?? ExploreSource.Feed(provider: .appleMusic, sections: shelves)
        if page.lacksCity, let city { feed.note = "Apple Music has nothing listed for \(city), so these are concerts from around the country." }
        return feed
    }

    /// Where an artist plays next, in the listener's country first.
    static func of(_ artist: OnlineArtist) async -> [UpcomingConcert] {
        await ConcertPlace.look()
        let country = await ConcertPlace.country()
        var args: JSON = ["name": artist.name, "id": OnlineArtistPage.id(artist), "country": country]
        async let all = Streaming.shared.ask([UpcomingConcert].self, "artistConcerts", args)
        // The nearest come before the rest of the country's.
        var near: [UpcomingConcert] = []
        if let place = ConcertPlace.area {
            args["place"] = place
            near = await Streaming.shared.ask([UpcomingConcert].self, "artistNearbyConcerts", args) ?? []
        }
        let known = Set(near.map(\.id))
        return near + (await countryFirst(await all ?? [])).filter { !known.contains($0.id) }
    }

    static func countryFirst(_ concerts: [UpcomingConcert]) async -> [UpcomingConcert] {
        let args: JSON = ["zones": concerts.map { $0.timeZone ?? NSNull() as Any }, "country": await ConcertPlace.country()]
        let order = (try? Core.call("desktop.place.countryFirst", args)).flatMap { try? Core.decode([Int].self, $0) } ?? []
        return order.count == concerts.count ? order.map { concerts[$0] } : concerts
    }
}

/// The cities there are, with a field to find one.
final class CityPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let field = NSSearchField()
    private let table = NSTableView()
    private var found = ConcertPlace.cities
    private weak var popover: NSPopover?

    static func show(from item: NSToolbarItem) {
        let popover = NSPopover()
        let picker = CityPicker(nibName: nil, bundle: nil)
        picker.popover = popover
        popover.contentViewController = picker
        popover.behavior = .transient
        popover.show(relativeTo: item)
    }

    override func loadView() {
        view = NSView()
        field.placeholderString = "Find a city"
        field.delegate = self
        table.headerView = nil
        table.addTableColumn(NSTableColumn(identifier: .init("city")))
        table.dataSource = self
        table.delegate = self
        table.style = .inset
        table.rowHeight = 26
        table.target = self
        table.action = #selector(choose)
        table.backgroundColor = .clear
        table.setAccessibilityLabel("Cities")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let near = commandButton("Use My Location", "location") { [weak self] in
            self?.popover?.close()
            ConcertPlace.useLocation()
        }
        view.add(field, scroll, near)
        activate(view.widthAnchor.constraint(equalToConstant: 280), view.heightAnchor.constraint(equalToConstant: 360),
                 field.topAnchor.constraint(equalTo: view.topAnchor, constant: 12), field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
                 field.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
                 scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: near.topAnchor, constant: -10),
                 near.leadingAnchor.constraint(equalTo: field.leadingAnchor), near.trailingAnchor.constraint(equalTo: field.trailingAnchor),
                 near.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12))
    }

    static func country(_ code: String) -> String { Locale.current.localizedString(forRegionCode: code) ?? code.uppercased() }

    func controlTextDidChange(_ note: Notification) {
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        found = text.isEmpty ? ConcertPlace.cities : ConcertPlace.cities.filter {
            $0.name.localizedStandardContains(text) || Self.country($0.country).localizedStandardContains(text)
        }
        table.reloadData()
        if !found.isEmpty, !text.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(insertNewline) else { return false }
        choose()
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { found.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let city = found[row], holder = NSView()
        let name = label(city.name), country = label(Self.country(city.country), 11, .regular, .secondaryLabelColor)
        let row = stack(.horizontal, 6, [name, country])
        if city.key == ConcertPlace.city?.key { row.addArrangedSubview(NSImageView(image: symbol("checkmark", 11, .semibold))) }
        holder.add(row)
        activate(row.leadingAnchor.constraint(equalTo: holder.leadingAnchor), row.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                 row.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor))
        return holder
    }

    @objc private func choose() {
        guard found.indices.contains(table.selectedRow) else { return }
        popover?.close()
        ConcertPlace.choose(found[table.selectedRow])
    }
}

/// One concert: when and where it is, its tickets, and what else the artist plays.
final class ConcertPage: OnlineHeroPage {
    struct Concert: Decodable {
        struct Ticket: Decodable { var name: String; var url: String }
        var artist: String
        var artistId: String?
        var artworkUrl: String?
        var date: String
        var time: String
        /// In UTC, as `2027-05-21T18:00:00Z`.
        var startsAt: String?
        var endsAt: String?
        var name: String
        var venue: String
        var city: String
        var address: String
        var mapUrl: String?
        var tickets: [Ticket]
        var stationUrl: String?
        var credit: String
        var upcoming: [UpcomingConcert]
    }

    private let item: OnlineItem
    private var concert: Concert?
    private var tickets: NSButton!, station: NSButton!, map: NSButton!, calendar: NSButton!

    static func page(_ item: OnlineItem) -> CustomPage {
        CustomPage(id: "online.concert.\(item.externalUrl ?? item.id)", title: item.title, symbol: "ticket") { ConcertPage(item) }
    }

    init(_ item: OnlineItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A concert in a row of an artist's page.
    static func card(_ concert: UpcomingConcert, artist: String) -> GridItem {
        // The details have the day too.
        let line = concert.details
        let item = OnlineItem(id: concert.id, title: artist, subtitle: line, artworkUrl: nil, externalUrl: concert.url, previewUrl: nil, duration: 0, trackCount: 0, year: 0,
                              kind: .concert, provider: .appleMusic, album: "")
        return GridItem(title: concert.city, subtitle: line, art: nil, symbol: "ticket", open: { Online.open(item) }, play: nil, menu: { Online.menu(item) })
    }

    /// The day as it is where the concert is.
    static func day(_ text: String?, _ zone: String?) -> String {
        guard let day = moment(text) else { return "" }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted).weekday()
        if let zone = zone.flatMap(TimeZone.init(identifier:)) { style.timeZone = zone }
        return day.formatted(style)
    }

    static func moment(_ text: String?) -> Date? { text.flatMap { try? Date($0, strategy: .iso8601) } }
    private static func unix(_ day: Date) -> Int64 { Int64(day.timeIntervalSince1970 * 1000) }

    override func loadView() {
        tickets = commandButton("Get Tickets", "ticket", primary: true) { [weak self] in self?.getTickets() }
        station = commandButton("Play Artist Station", "dot.radiowaves.left.and.right") { [weak self] in
            guard let url = self?.concert?.stationUrl, let problem = Player.shared.online.open(address: url) else { return }
            Notices.show("Can’t play this", problem, symbol: "link")
        }
        map = commandButton("Open Map", "map") { [weak self] in self?.concert?.mapUrl.map(Self.browse) }
        calendar = commandButton("Add to Calendar", "calendar.badge.plus") { [weak self] in self?.addToCalendar() }
        let item = item
        let more = PullButton("More", "ellipsis") { Online.menu(item, onPage: true).taken }
        hero = HeroView(round: false, symbol: "ticket", buttons: [tickets, calendar, map, station, more]) { [weak self] in
            guard let concert = self?.concert else { return }
            RootViewController.current?.go(.custom(OnlineArtistPage.page(OnlineArtist(provider: .appleMusic, id: concert.artistId ?? "", name: concert.artist))))
        }
        super.loadView()
        for button in [tickets, station, map, calendar] { button?.isHidden = true }
        hero.set(title: item.title, link: nil, details: item.subtitle)
        show(picture: item.artworkUrl)
    }

    override func reload() {
        guard !isRead else { return }
        isRead = true
        isWorking = true
        Task {
            defer { isWorking = false }
            guard let url = item.externalUrl, let found = await Streaming.shared.ask(Concert.self, "concert", ["url": url]) else {
                return show([], empty: nothing())
            }
            show(found, await Concerts.countryFirst(found.upcoming))
        }
    }

    func show(_ concert: Concert, _ upcoming: [UpcomingConcert]) {
        self.concert = concert
        tickets.isHidden = concert.tickets.isEmpty
        station.isHidden = concert.stationUrl == nil
        map.isHidden = concert.mapUrl == nil
        calendar.isHidden = Self.moment(concert.startsAt) == nil
        let place = [concert.venue, concert.address.isEmpty ? concert.city : concert.address].filter { !$0.isEmpty }.joined(separator: ", ")
        let lines = [place, concert.tickets.isEmpty ? "Apple Music doesn’t have a ticket link for this concert" : "", concert.credit].filter { !$0.isEmpty }
        hero.set(title: concert.name.isEmpty ? concert.artist : concert.name, link: concert.artist,
                 details: [concert.date, concert.time].filter { !$0.isEmpty }.joined(separator: " · "), description: lines.joined(separator: "\n"))
        show(picture: concert.artworkUrl ?? item.artworkUrl)
        Task {
            hero.show(header: await LivingCovers.artist(concert.artist, id: concert.artistId ?? NSNull(), pixels: 1080)?.url)
        }
        show([OnlineShelf("More upcoming concerts", .songs, upcoming.map { Self.card($0, artist: concert.artist) })], empty: nil)
    }

    private static func browse(_ link: String) {
        guard let url = URL(string: link), ["https", "http"].contains(url.scheme) else { return }
        NSWorkspace.shared.open(url)
    }

    private func getTickets() {
        guard let sellers = concert?.tickets, let first = sellers.first else { return }
        guard sellers.count > 1 else { return Self.browse(first.url) }
        NSMenu(sellers.map { seller in ActionItem(seller.name.isEmpty ? URL(string: seller.url)?.host ?? "Tickets" : seller.name) { Self.browse(seller.url) } }).drop(from: tickets)
    }

    /// Straight from a card, to the first shop that has them.
    static func getTickets(_ item: OnlineItem) {
        Task {
            let found = item.externalUrl == nil ? nil : await Streaming.shared.ask(Concert.self, "concert", ["url": item.externalUrl!])
            guard let found else { return Notices.show("Couldn’t look for tickets", OnlinePlayback.unreachable, symbol: "ticket") }
            guard let shop = found.tickets.first else { return Notices.show("No tickets here", "Apple Music doesn’t have a ticket link for this concert.", symbol: "ticket") }
            browse(shop.url)
        }
    }

    /// The calendar file of the concert, which Calendar asks about before it adds anything.
    static func calendarFile(_ concert: Concert, id: String) -> String? {
        guard let start = moment(concert.startsAt) else { return nil }
        let name = concert.name.isEmpty ? concert.artist : concert.name
        let place = [concert.venue, concert.address.isEmpty ? concert.city : concert.address].filter { !$0.isEmpty }.joined(separator: ", ")
        let occasion: JSON = ["id": id, "name": name, "place": place, "startsAt": unix(start), "endsAt": moment(concert.endsAt).map(unix) ?? NSNull()]
        return (try? Core.call("desktop.calendar.file", ["occasion": occasion, "now": unix(Date())])).flatMap(Core.object) as? String
    }

    private func addToCalendar() {
        guard let concert, let text = Self.calendarFile(concert, id: item.id) else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Concert \(UUID().uuidString.prefix(8)).ics")
        do {
            try text.write(to: file, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(file)
        } catch {
            Notices.show("Couldn’t add this to your calendar", error.localizedDescription, symbol: "calendar")
        }
    }
}
