import Foundation

/// Adds songs like the one that plays before the queue runs out.
@MainActor
enum SmartQueue {
    static let key = "Player.Stream.SmartQueue"
    /// The songs it brought, which the queue marks.
    private(set) static var added: Set<String> = []
    static var isOn: Bool { Settings.shared.bool(key) }

    static func toggle() {
        Settings.shared.set(key, !isOn)
        Notices.show(isOn ? "Smart queue is on" : "Smart queue is off",
                     isOn ? "Similar songs are added when the queue runs out." : "The queue ends with its last song.", symbol: "sparkles")
        extend(.shared)
    }

    static func extend(_ player: Player) {
        guard isOn, let now = player.now, player.queue.beginExtending(isVideo: now.isVideo) else { return }
        let files = player.queue.files
        Task {
            let isOnline = Streaming.isOn && Streaming.isOnline
            // Without a client only the library is looked in, which needs one all the same.
            let catalog = Library.shared.current()
            let named = await names(of: files, catalog)
            let liked = await names(of: favourites, catalog)
            let taste = Settings.shared.call("suggestions.taste", ["songs": OnlinePlayback.json(liked)]) ?? JSON()
            let playing: JSON = ["path": now.path, "title": now.title, "artist": now.artist]
            let found = await Streaming.shared.ask([String].self, "moreSongs", ["playing": playing, "queued": OnlinePlayback.json(named), "taste": taste, "isOnline": isOnline],
                                                   with: .some(catalog)) ?? []
            guard player.queue.endExtending(), !found.isEmpty, isOn else { return }
            added.formUnion(found)
            player.append(found)
            Notices.show("Smart queue", "Added \(Format.count(found.count, "similar song")).", symbol: "sparkles")
        }
    }

    private static func names(of paths: [String], _ catalog: Catalog?) async -> [Named] {
        paths.isEmpty ? [] : await Streaming.shared.ask([Named].self, "namesOf", ["paths": paths], with: .some(catalog)) ?? []
    }

    private static var favourites: [String] {
        let found = try? Core.data { rise_playlists_call(Settings.shared.handle, Library.shared.handle, Folders.playlists, "favouritePaths", "{}", $0) }
        return found.flatMap(Core.object) as? [String] ?? []
    }

    struct Named: Codable { var path: String; var title: String; var artist: String }
}
