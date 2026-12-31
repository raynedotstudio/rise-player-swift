import Foundation

enum RepeatMode: UInt8 { case off, all, one }

/// The play queue. Its order, shuffle and what follows what are the core's.
final class Queue {
    private let handle: OpaquePointer
    private(set) var files: [String] = []
    private(set) var index = 0
    var isShuffling = false
    var repeats = RepeatMode.off
    /// Nothing follows the song that plays, once.
    var stopsAfter = false

    init() {
        var out: OpaquePointer?
        guard rise_queue_create(.random(in: 0 ... .max), &out) == 0, let out else { fatalError("No play queue") }
        handle = out
    }

    deinit { rise_queue_destroy(handle) }

    private struct Snapshot: Decodable { var files: [String]?; var index: Int }

    private func read() {
        guard let now = try? Core.decode(Snapshot.self, Core.data { rise_queue_snapshot(handle, .max, $0) }) else { return }
        files = now.files ?? []
        index = now.index
    }

    var current: String? { files.indices.contains(index) ? files[index] : nil }

    /// Positions in the order they play.
    var order: [Int] {
        (try? Core.decode([Int].self, Core.data { rise_queue_playback_order(handle, isShuffling, $0) })) ?? Array(files.indices)
    }

    func replace(_ paths: [String], at start: Int) {
        var changed = false
        _ = rise_queue_replace(handle, Core.text(paths), start, &changed)
        read()
        if isShuffling { _ = rise_queue_rebuild_shuffle(handle, index) }
    }

    func add(_ paths: [String], next: Bool) {
        _ = rise_queue_add(handle, Core.text(paths), next, isShuffling)
        read()
    }

    func fill(around path: String, with files: [String]) {
        var filled = false
        _ = rise_queue_fill_from_folder(handle, path, Core.text(files), isShuffling, &filled)
        read()
    }

    enum Removal: Int32 { case nothing, removed, currentRemoved, everything }

    func remove(_ positions: [Int]) -> Removal {
        var out: Int32 = 0
        _ = rise_queue_remove(handle, Core.text(positions), isShuffling, &out)
        read()
        return Removal(rawValue: out) ?? .nothing
    }

    /// Whether that was not the order already.
    @discardableResult
    func edit(_ order: [Int]) -> Bool {
        var changed = false
        _ = rise_queue_edit(handle, Core.text(order), isShuffling, &changed)
        read()
        return changed
    }

    /// The order after one of the core's ways of arranging a queue.
    func arranged(_ how: String, _ more: JSON = [:]) -> [Int]? {
        let args = ["order": order, "current": index].merging(more) { $1 }
        return (try? Core.call("queue." + how, args)).flatMap(Core.object) as? [Int]
    }

    /// Positions of what has played, what follows, and of the other songs of the album that plays.
    var played: [Int] { let order = order; return Array(order.prefix(order.firstIndex(of: index) ?? 0)) }
    var upNext: [Int] { let order = order; return Array(order.dropFirst((order.firstIndex(of: index) ?? -1) + 1)) }

    func undo() -> Bool {
        var undone = false, shuffling = false
        _ = rise_queue_undo(handle, isShuffling, &undone, &shuffling)
        if undone { isShuffling = shuffling }
        read()
        return undone
    }

    func clear() { _ = rise_queue_clear(handle); read() }

    func jump(to position: Int) {
        _ = try? Core.data { rise_queue_call(handle, "jumpTo", Core.text(["index": position, "shuffling": isShuffling]), $0) }
        read()
    }

    func setShuffle(_ on: Bool) {
        isShuffling = on && files.count > 1
        _ = isShuffling ? rise_queue_rebuild_shuffle(handle, index) : rise_queue_reset_shuffle(handle)
        read()
    }

    func nextRepeat() {
        var next: UInt8 = 0
        _ = rise_repeat_mode_next(repeats.rawValue, files.count > 1, &next)
        repeats = RepeatMode(rawValue: next) ?? .off
    }

    var canStep: (previous: Bool, next: Bool) {
        var previous = false, next = false
        _ = rise_queue_can_step(handle, repeats == .all, isShuffling, &previous, &next)
        return (previous, next)
    }

    func step(forward: Bool) -> Bool {
        var moved = false
        _ = forward ? rise_queue_step_next(handle, repeats == .all, isShuffling, &moved)
            : rise_queue_step_previous(handle, repeats == .all, isShuffling, &moved)
        read()
        return moved
    }

    enum End: Int32 { case replay, advance, stop }

    func atEnd() -> End {
        var out: Int32 = 2
        _ = rise_queue_track_end_action(handle, repeats.rawValue, isShuffling, stopsAfter, &out)
        return End(rawValue: out) ?? .stop
    }

    /// What follows without a gap, for the player to get ready.
    var next: String? {
        struct Upcoming: Decodable { var next: String? }
        let data = try? Core.data { rise_queue_upcoming(handle, repeats.rawValue, isShuffling, stopsAfter, $0) }
        return data.flatMap { try? Core.decode(Upcoming.self, $0) }?.next
    }

    func ask(_ method: String, _ args: JSON) -> Data? {
        defer { read() }
        return try? Core.data { rise_queue_call(handle, method, Core.text(args), $0) }
    }

    enum Gathered: Int { case over, nothing, appended, inserted }

    /// A song of a list that was looked up, in its place.
    func gather(_ path: String?, at place: Int) -> Gathered {
        var out = RiseGathered(0)
        _ = rise_queue_gather(handle, place, path, isShuffling, &out)
        read()
        return Gathered(rawValue: Int(out)) ?? .over
    }

    /// A copy of a song from elsewhere takes its place.
    func replace(song path: String, with copy: String) {
        _ = rise_queue_replace_song(handle, path, copy)
        read()
    }

    func wentOn(to path: String) -> Bool {
        var moved = false
        _ = rise_queue_went_on_to(handle, path, repeats == .all, isShuffling, &moved)
        read()
        return moved
    }
}
