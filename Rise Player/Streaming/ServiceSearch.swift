import AppKit

/// Searches the whole catalogue of the first service while the library is searched, for the page with the results.
/// The core says what to ask as the listener types and which kinds are listed.
@MainActor
final class ServiceSearch {
    static let shared = ServiceSearch()
    static let filters = ["all", "songs", "albums", "artists", "videos", "playlists"]

    struct Results: Decodable {
        var songs: [OnlineItem] = []
        var albums: [OnlineItem] = []
        var artists: [OnlineItem] = []
        var videos: [OnlineItem] = []
        var playlists: [OnlineItem] = []

        subscript(kind: String) -> [OnlineItem] {
            get {
                switch kind { case "songs": songs; case "albums": albums; case "artists": artists; case "videos": videos; default: playlists }
            }
            set {
                switch kind { case "songs": songs = newValue; case "albums": albums = newValue; case "artists": artists = newValue; case "videos": videos = newValue; default: playlists = newValue }
            }
        }
    }

    private struct Step: Decodable {
        struct Question: Decodable { var number: Int; var query: String; var category: String }
        var isNew: Bool
        var ask: Question?
        var isSearching: Bool
    }

    private var page: Any?
    private var results = Results()
    private var service: Service?
    private var number = 0

    /// Asks nobody when streaming is off, nobody is signed in or there is no connection.
    func find(_ query: String, filter: String) async -> [OnlineSearch.Found] {
        number += 1
        let number = number
        guard Streaming.isOn, Streaming.isOnline, Streaming.hasKeptSessions else { return [] }
        // Someone who types is not done yet.
        try? await Task.sleep(for: .milliseconds(300))
        guard number == self.number, let found = await Task.detached(operation: { Streaming.shared.services.first }).value, number == self.number else { return [] }
        service = found
        page = page ?? Streaming.shared.call("searchPage.open")
        guard let page, var step = Streaming.shared.call(Step.self, "searchPage.look", ["page": page, "query": query, "provider": found.rawValue, "filter": filter]) else { return [] }
        if step.isNew { results = Results() }
        while let question = step.ask {
            let kinds = await answer(question, number)
            guard number == self.number else { return [] }
            let args: JSON = ["page": page, "question": OnlinePlayback.json(Asked(question)), "kinds": kinds ?? NSNull()]
            guard let next = Streaming.shared.call(Step?.self, "searchPage.answered", args) ?? nil else { break }
            step = next
        }
        return Self.filters.dropFirst().filter { filter == "all" || filter == $0 }.compactMap { kind in
            let items = results[kind]
            return items.isEmpty ? nil : .init(kind: kind, service: found.name, items: items.map { .online($0, in: items) })
        }
    }

    private struct Asked: Encodable {
        var number: Int, query: String, category: String
        init(_ it: Step.Question) { (number, query, category) = (it.number, it.query, it.category) }
    }

    /// The kinds that were found; none when the service did not answer.
    private func answer(_ question: Step.Question, _ number: Int) async -> [String]? {
        if question.category == "all" {
            guard let found = await Streaming.shared.ask(Results.self, "search", ["term": question.query]) else { return nil }
            guard number == self.number else { return nil }
            results = found
            return Self.filters.dropFirst().filter { !found[$0].isEmpty }
        }
        let known = results[question.category].map(OnlinePlayback.json)
        guard let more = await Streaming.shared.ask([OnlineItem].self, "searchFurther", ["term": question.query, "category": question.category, "known": known]),
              number == self.number else { return nil }
        results[question.category] += more
        return [question.category]
    }

    /// Shelves of the service for the page before anything is searched, as on Windows two at most.
    static func start() async -> [GridSection] {
        guard Streaming.isOn, Streaming.hasKeptSessions, Streaming.isOnline else { return [] }
        let source = ExploreSource.shared
        await source.read()
        guard let tab = source.tabs.first else { return [] }
        let feed = source.isFresh(tab) ? source.keptFeed(tab) : await source.load(tab)
        let shelves = (feed?.sections ?? []).filter { $0.layout == "horizontalCards" && !$0.items.isEmpty }.prefix(2)
        return shelves.map { shelf in GridSection(title: shelf.title, style: .card, items: shelf.items.prefix(12).map { .online($0, in: shelf.items) }, size: .small, isStrip: true) }
    }
}
