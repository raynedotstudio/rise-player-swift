import AppKit

extension Notification.Name {
    /// A setting has changed; `object` is its key.
    static let settingChanged = Notification.Name("RiseSettingChanged")
    static let libraryChanged = Notification.Name("RiseLibraryChanged")
    static let playlistsChanged = Notification.Name("RisePlaylistsChanged")
    static let recentChanged = Notification.Name("RiseRecentChanged")
}

/// The settings file, whose keys, defaults and rules are the core's.
final class Settings: @unchecked Sendable {
    static let shared = Settings()
    let handle: OpaquePointer

    private init() {
        Folders.make()
        let file = Folders.state + "/settings.json"
        let chosen = (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap(Core.object) as? JSON ?? [:]
        var out: OpaquePointer?
        var opened: Int32 = 0
        // Better to play without what was chosen than not at all.
        if rise_settings_open(file, &out, &opened) != 0 { _ = rise_settings_open(Folders.spare() + "/settings.json", &out, &opened) }
        guard let out else { fatalError("The settings cannot be opened") }
        handle = out
        for (key, value) in Self.usual where chosen[key] == nil { rise_settings_set(handle, key, Core.text(value)) }
    }

    /// Where a Mac's habit is not the core's default. A list selects with one click, and opens with two.
    private static let usual: [String: Any] = ["Hub.DoubleClickPlays": true]

    func value(_ key: String) -> Any? {
        (try? Core.data { rise_settings_get(handle, key, $0) }).flatMap(Core.object)
    }

    func bool(_ key: String) -> Bool { value(key) as? Bool ?? false }
    func int(_ key: String) -> Int { (value(key) as? NSNumber)?.intValue ?? 0 }
    func string(_ key: String) -> String { value(key) as? String ?? "" }
    func strings(_ key: String) -> [String] { value(key) as? [String] ?? [] }

    /// What a setting is until the listener changes it.
    func usual(_ key: String) -> Any? {
        Self.usual[key] ?? ((try? Core.call("settings.rule", ["key": key])).flatMap(Core.object) as? JSON)?["default"]
    }

    func set(_ key: String, _ value: Any) {
        let text = Core.text(value)
        if rise_settings_set(handle, key, text) != 0 {
            // It holds until the app quits, even if the disk is full and it can't be written down.
            guard let now = self.value(key), Core.text(now) == text else { return }
        }
        told(key)
    }

    /// Puts a setting back to its default.
    func remove(_ key: String) {
        if let usual = Self.usual[key] { return set(key, usual) }
        guard rise_settings_remove(handle, key) == 0 else { return }
        told(key)
    }

    /// The languages to prefer for sound or subtitles, best first: those chosen, or what suits the Mac's region.
    func languages(_ key: String) -> [String] {
        let usual = { (try? Core.call("settings.usualLanguages")).flatMap(Core.object) as? String ?? "" }
        return (value(key) as? String ?? usual()).split(separator: ",").map(String.init)
    }

    func change(list key: String, _ items: [String], add: Bool) {
        guard rise_settings_list_change(handle, key, Core.text(items), add) == 0 else { return }
        told(key)
    }

    func call(_ method: String, _ args: JSON = [:]) -> Any? {
        (try? Core.data { rise_settings_call(handle, method, Core.text(args), $0) }).flatMap(Core.object)
    }

    /// How a page was last sorted or shown.
    func view(_ name: String) -> String? { call("views.chosen", ["name": name]) as? String }
    func keep(view name: String, _ value: String) { _ = call("views.choose", ["name": name, "value": value]) }

    /// For what the core changed by itself.
    func told(_ key: String) {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .settingChanged, object: key) }
    }

    // MARK: Played lately

    func recent() -> [RecentItem] {
        (try? Core.decode([RecentItem].self, Core.data { rise_settings_recent(handle, $0) })) ?? []
    }

    func record(_ item: RecentItem) {
        guard let data = try? JSONEncoder().encode(item) else { return }
        _ = rise_settings_recent_record(handle, String(decoding: data, as: UTF8.self))
        NotificationCenter.default.post(name: .recentChanged, object: nil)
    }

    /// Gives items their right names. The order stays, for the core puts the last one it is told of first.
    func rename(_ found: [String: (title: String, artist: String, album: String)]) {
        let all = recent()
        guard let last = all.lastIndex(where: { found[$0.path] != nil }) else { return }
        for var item in all[...last].reversed() {
            if let name = found[item.path] { (item.title, item.artist, item.album) = (name.title, name.artist, name.album) }
            guard let data = try? JSONEncoder().encode(item) else { continue }
            _ = rise_settings_recent_record(handle, String(decoding: data, as: UTF8.self))
        }
        NotificationCenter.default.post(name: .recentChanged, object: nil)
    }

    func forgetRecent(_ path: String?) {
        _ = rise_settings_recent_clear(handle, path)
        NotificationCenter.default.post(name: .recentChanged, object: nil)
    }

    // MARK: Where files were left

    enum Resume { case fromStart, seek(Int64), offer(Int64) }

    func resume(_ path: String) -> Resume {
        var kind: Int32 = 0
        var ms: Int64 = 0
        guard rise_settings_resume_start(handle, path, &kind, &ms) == 0 else { return .fromStart }
        return kind == 1 ? .seek(ms) : kind == 2 ? .offer(ms) : .fromStart
    }

    func left(_ path: String, at position: Int64, of duration: Int64) {
        var changed = false
        _ = rise_settings_resume_update(handle, path, position, duration, &changed)
    }

    func forgetPositions() { _ = rise_settings_resume_clear(handle, nil) }
}

struct RecentItem: Codable {
    var path: String
    var title: String
    var artist: String
    var album: String
    var isVideo: Bool
}
