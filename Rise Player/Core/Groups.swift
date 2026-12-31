import Foundation

/// What a page can be grouped by, in the core's words.
enum GroupBy: String, CaseIterable { case none, title, album, artist, genre, trackCount, year, created, modified, length, decade, source }

/// Rows under one heading, as places in the list.
struct RowGroup {
    var title: String
    var rows: [Int]
}

/// A letter at the side of a list, and the group it goes to. A letter without one is dimmed.
struct JumpLetter: Decodable {
    var letter: String
    var group: Int?
}

/// The grouping of a list, which the core works out from one value for each row.
enum Groups {
    private struct Answer: Decodable { var key: Key?; var rows: [Int] }
    private struct Titles: Decodable { var groups: [Answer]; var letters: [JumpLetter] }
    private struct Length: Decodable { var from: Int?; var to: Int? }

    private enum Key: Decodable {
        case text(String), number(Int)
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Int.self) { self = .number(number) } else { self = .text(try value.decode(String.self)) }
        }
    }

    static func make(_ entries: [Entry], by: GroupBy, section: Section, descending: Bool) -> (groups: [RowGroup], letters: [JumpLetter]) {
        guard by != .none, !entries.isEmpty else { return ([], []) }
        let days = Days()
        let rows: [Any] = entries.map { entry -> Any in
            switch by {
            case .album: entry.album
            case .artist: entry.artist
            case .genre: entry.genre
            case .trackCount: entry.trackCount
            case .year, .decade: entry.year
            case .created: days.number(entry.createdMs)
            case .modified: days.number(entry.modifiedMs)
            case .length: entry.durationMs
            case .source: entry.source ?? 1
            case .title, .none: entry.title
            }
        }
        if by == .title {
            guard let made = try? Core.decode(Titles.self, Core.call("library.groupByTitle", ["rows": rows, "descending": descending])) else { return ([], []) }
            return (made.groups.map { RowGroup(title: name($0.key, by, section, days), rows: $0.rows) }, made.letters)
        }
        let args: JSON = ["rows": rows, "by": by.rawValue, "kind": section.rawValue, "descending": descending]
        let made = (try? Core.decode([Answer].self, Core.call("library.group", args))) ?? []
        return (made.map { RowGroup(title: name($0.key, by, section, days), rows: $0.rows) }, [])
    }

    private static func name(_ key: Key?, _ by: GroupBy, _ section: Section, _ days: Days) -> String {
        switch (key, by) {
        case (.text(let text), _): return text
        case (.number(let number), .trackCount): return Format.count(number, "track")
        case (.number(let number), .created), (.number(let number), .modified): return days.name(number)
        case (.number(let number), .decade): return "\(number)s"
        case (.number(let number), .length):
            let all = lengths(section)
            return all.indices.contains(number) ? all[number].title : "Unknown"
        case (.number(let number), .source):
            let names = [(1, "On this Mac"), (2, "Apple Music"), (4, "Spotify"), (8, "Internet")].filter { number & $0.0 != 0 }.map(\.1)
            return names.isEmpty ? "Unknown" : names.joined(separator: " and ")
        case (.number(let number), _): return String(number)
        case (nil, _): return "Unknown"
        }
    }

    static func lengths(_ section: Section) -> [(title: String, from: Int?, to: Int?)] {
        named((try? Core.decode([Length].self, Core.call("library.lengths", ["kind": section.rawValue]))) ?? [])
    }

    private static func named(_ lengths: [Length]) -> [(title: String, from: Int?, to: Int?)] {
        lengths.map { length in
            let title = switch (length.from, length.to) {
            case (nil, let to?): "Under \(to) min"
            case (let from?, nil): "Over \(from) min"
            case (let from?, let to?): "\(from) to \(to) min"
            default: "Any"
            }
            return (title, length.from, length.to)
        }
    }

    struct Usual { var days: [Int] = []; var ratings: [Int] = []; var lengths: [(title: String, from: Int?, to: Int?)] = [] }

    /// The filters that are always offered.
    static func usual(_ section: Section) -> Usual {
        struct Kept: Decodable { var addedDays: [Int]; var ratings: [Int]; var lengths: [Length] }
        guard let kept = try? Core.decode(Kept.self, Core.call("library.usualFilters", ["kind": section.rawValue])) else { return Usual() }
        return Usual(days: kept.addedDays, ratings: kept.ratings, lengths: named(kept.lengths))
    }

    /// The core counts days as .NET does, from the year 1.
    private struct Days {
        private let toUnix = 719_162
        private let offset = Double(TimeZone.current.secondsFromGMT())
        private let words: DateFormatter = {
            let words = DateFormatter()
            words.dateStyle = .long
            words.timeStyle = .none
            words.timeZone = TimeZone(identifier: "UTC")
            return words
        }()

        func number(_ ms: Int64) -> Int { ms <= 0 ? 0 : Int(floor((Double(ms) / 1000 + offset) / 86_400)) + toUnix }
        func name(_ day: Int) -> String { words.string(from: Date(timeIntervalSince1970: Double(day - toUnix) * 86_400)) }
    }

    static func startsDescending(_ by: GroupBy, _ sort: Sort) -> Bool {
        (try? Core.call("library.startsDescending", ["by": by.rawValue, "sort": sort.by, "descending": sort.descending])).flatMap(Core.object) as? Bool ?? false
    }

    /// Groups that were the sorted list cut up stay so when it is sorted another way.
    static func afterSort(_ by: GroupBy, _ descending: Bool, before: Sort, after: Sort) -> (GroupBy, Bool) {
        struct Kept: Decodable { var by: String; var descending: Bool }
        let args: JSON = ["grouping": ["by": by.rawValue, "descending": descending], "before": before.by, "sort": after.by, "descending": after.descending]
        guard by != .none, let kept = try? Core.decode(Kept.self, Core.call("library.afterSort", args)), let now = GroupBy(rawValue: kept.by) else { return (by, descending) }
        return (now, kept.descending)
    }
}
