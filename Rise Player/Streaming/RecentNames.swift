import Foundation

/// Names the songs that were played before anybody knew what they are called, and are kept as “Spotify”.
@MainActor
enum RecentNames {
    private static var isLooking = false

    static func isUnnamed(_ title: String, _ path: String) -> Bool {
        Service.allCases.contains { $0.name == title } && Service(path: path) != nil
    }

    static func repair() {
        guard !isLooking else { return }
        let paths = Settings.shared.recent().filter { isUnnamed($0.title, $0.path) }.map(\.path)
        guard !paths.isEmpty, Streaming.isOn else { return }
        isLooking = true
        Task {
            defer { isLooking = false }
            var found = await Task.detached { paths.reduce(into: [String: SongNames.Details]()) { $0[$1] = SongNames.shared.details(of: $1) } }.value
            let missing = paths.filter { found[$0].map { $0.title.isEmpty } ?? true }
            if !missing.isEmpty, Streaming.isOnline { found.merge(await SongNames.shared.find(missing)) { $1 } }
            use(found)
        }
    }

    static func use(_ found: [String: SongNames.Details]) {
        let named = found.filter { !isUnnamed($0.value.title, $0.key) }
        if !named.isEmpty { Settings.shared.rename(named.mapValues { ($0.title, $0.artist, $0.album) }) }
    }
}
