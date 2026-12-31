import Foundation

enum QueueSort: String, CaseIterable {
    case title, artist, album, length
    var title: String { rawValue.capitalized }
}

/// The ways to rearrange the queue. Each is one change that can be undone.
extension Player {
    private var songs: [Entry] { Library.shared.recent()?.rows(for: queue.files) ?? [] }

    func arrangeUpNext(_ how: String, _ more: JSON = [:], as name: String = "Reorder Queue") {
        if let order = queue.arranged(how, more) { arrange(order, as: name) }
    }

    func playNext(_ positions: [Int]) { arrangeUpNext("playNext", ["picked": positions], as: "Play Next") }
    func playLast(_ positions: [Int]) { arrangeUpNext("playLast", ["picked": positions], as: "Play Last") }
    func move(_ positions: [Int], before: Int?) { arrangeUpNext("moveBefore", ["picked": positions, "before": before ?? NSNull()], as: "Move") }
    /// Adds files at a place of what is up next, or at its end.
    func insert(_ paths: [String], before: Int?) {
        let first = queue.files.count
        enqueue(paths, next: false)
        if let before, first > 0 { move(Array(first ..< queue.files.count), before: before) }
    }

    func nudge(_ position: Int, by offset: Int) { arrangeUpNext("nudge", ["track": position, "offset": offset], as: "Move") }

    func sortUpNext(by sort: QueueSort) {
        let songs = songs, order = queue.order
        guard songs.count == queue.files.count else { return }
        switch sort {
        case .title: arrangeUpNext("sortByName", ["names": order.map { songs[$0].title }], as: "Sort Queue")
        case .artist: arrangeUpNext("sortByName", ["names": order.map { songs[$0].artist }], as: "Sort Queue")
        case .album: arrangeUpNext("sortByName", ["names": order.map { songs[$0].album }], as: "Sort Queue")
        case .length: arrangeUpNext("sortByLength", ["lengths": order.map { songs[$0].durationMs }], as: "Sort Queue")
        }
    }

    func removeDuplicates() {
        let songs = songs, before = queue.files.count
        guard songs.count == before else { return }
        let kept = queue.order.map { ["path": queue.files[$0], "title": songs[$0].title, "artist": songs[$0].artist] as JSON }
        arrangeUpNext("removeDuplicates", ["songs": kept], as: "Remove Duplicates")
        let gone = before - queue.files.count
        Notices.show(gone == 0 ? "There are no duplicates in the queue" : "Removed \(Format.count(gone, "song"))", "", symbol: "rectangle.stack.badge.minus")
    }

    func removeEverything(by artist: String) {
        let songs = songs
        guard songs.count == queue.files.count else { return }
        removeFromQueue(songs.indices.filter { songs[$0].artist == artist && $0 != queue.index }, as: "Remove Songs by \(artist)")
    }

    func clearPlayed() { arrangeUpNext("clearPlayed", as: "Clear History") }
    func clearUpNext() { arrangeUpNext("clearUpNext", as: "Clear Up Next") }

    /// The other songs of the album that plays, in its own order.
    var restOfAlbum: [Int] {
        let songs = songs
        guard songs.count == queue.files.count, songs.indices.contains(queue.index), !songs[queue.index].album.isEmpty else { return [] }
        let list = queue.order.map { ["position": $0, "path": queue.files[$0], "album": songs[$0].album, "artist": songs[$0].artist] as JSON }
        return (try? Core.call("queue.restOfAlbum", ["songs": list, "current": queue.index])).flatMap(Core.object) as? [Int] ?? []
    }
}
