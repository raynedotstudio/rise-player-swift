import Foundation
import MusicKit

/// A song has another number in the store of each country, and Apple Music plays only those of the listener's own. A number that was
/// found in another country's is changed here for that of the same recording.
@MainActor
enum AppleStore {
    enum Answer: Equatable { case asItIs, other(String), missing }

    private struct Results: Decodable { var results: [Found] }
    struct Found: Decodable {
        var trackId: Int?
        var trackName: String?
        var artistName: String?
        var collectionName: String?
        var trackTimeMillis: Int64?
        /// False for one that is only sold.
        var isStreamable: Bool?
    }

    private static var known: [String: Answer] = [:]
    private static var country: String?

    /// What is known about it already, without asking.
    static func number(for id: String) -> String { if case .other(let own)? = known[id] { own } else { id } }

    /// What the song is called in the listener's store. Nil when that cannot be told now.
    static func look(up id: String, _ details: OnlinePlayback.Details?) async -> Answer? {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        if let answer = known[id] { return answer }
        let here = await ownCountry()
        guard let own = await ask("lookup", ["id": id, "country": here]) else { return nil }
        if own.contains(where: { $0.isStreamable != false }) { return keep(.asItIs, id) }
        // What it is called, by whoever sold it: what the app has may be short of the length.
        var wanted = own.first
        if wanted == nil { wanted = await ask("lookup", ["id": id, "country": "us"])?.first }
        if wanted == nil, let details {
            wanted = Found(trackName: details.title, artistName: details.artist, collectionName: details.album, trackTimeMillis: details.duration)
        }
        guard let wanted, let title = wanted.trackName, let artist = wanted.artistName, !title.isEmpty,
              let found = await ask("search", ["term": plain(title) + " " + artist, "entity": "song", "limit": "50", "country": here]) else { return nil }
        return keep(same(as: wanted, in: found).map { .other(String($0)) } ?? .missing, id)
    }

    private static func keep(_ answer: Answer, _ id: String) -> Answer {
        known[id] = answer
        return answer
    }

    /// The same recording: its name but for who is featured, one of its artists and its length. Rather from the same album.
    static func same(as wanted: Found, in found: [Found]) -> Int? {
        let title = plain(wanted.trackName ?? ""), length = wanted.trackTimeMillis ?? 0
        func away(_ one: Found) -> Int64 { length == 0 ? 0 : abs((one.trackTimeMillis ?? 0) - length) }
        let fits = found.filter { one in
            one.trackId != nil && one.isStreamable != false && plain(one.trackName ?? "") == title && away(one) <= 3000
                && !artists(one.artistName ?? "").isDisjoint(with: artists(wanted.artistName ?? ""))
        }
        func isHome(_ one: Found) -> Bool { plain(one.collectionName ?? "") == plain(wanted.collectionName ?? "") }
        return fits.min { (isHome($0) ? 0 : 1, away($0)) < (isHome($1) ? 0 : 1, away($1)) }?.trackId
    }

    private static func plain(_ name: String) -> String {
        name.replacing(#/\s*[\(\[](feat\.?|ft\.?|with)\s[^\)\]]*[\)\]]/#.ignoresCase(), with: "").replacing("’", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }

    private static func artists(_ names: String) -> Set<String> {
        Set(plain(names).split(separator: #/\s*(?:,|&|\sfeat\.?\s|\sx\s)\s*/#).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// That of the account that plays, or else that of the Mac.
    private static func ownCountry() async -> String {
        if let country { return country }
        let code = (try? await MusicDataRequest.currentCountryCode).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? ExploreSource.country
        country = code
        return code
    }

    private static func ask(_ what: String, _ query: [String: String]) async -> [Found]? {
        var address = URLComponents(string: "https://itunes.apple.com/" + what)!
        address.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = address.url, let (data, answer) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 6)),
              (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(Results.self, from: data))?.results
    }
}
