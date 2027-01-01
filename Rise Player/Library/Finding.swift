import AppKit

/// What the listener looks for on a page: every word of it has to be somewhere in what is listed.
struct Wanted: Equatable {
    private let words: [String]
    var isEmpty: Bool { words.isEmpty }

    init(_ text: String = "") { words = Self.plain(text).split(separator: " ").map(String.init) }

    /// Without capitals and accents, as few people type them.
    static func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    /// `text` is plain already.
    func fits(plain text: String) -> Bool { words.allSatisfy(text.contains) }
    func fits(_ entry: Entry) -> Bool { isEmpty || fits(plain: entry.plain) }

    @MainActor
    func fits(_ item: GridItem) -> Bool { isEmpty || fits(plain: item.plain) }
}

extension Entry {
    /// Its title, artist and album, to look for words in.
    var plain: String { Wanted.plain([title, artist, album].joined(separator: "\n")) }
}

extension GridItem {
    /// What the library knows is better than the line under the title, which can be a number of tracks. That line has the length after a tab.
    @MainActor
    fileprivate var plain: String {
        let more = entry.map { $0.isPerson ? [] : [$0.artist, $0.album] } ?? [subtitle.components(separatedBy: "\t")[0]]
        return Wanted.plain(([title, words] + more).joined(separator: "\n"))
    }
}

/// A page about one thing, where the field in the toolbar looks among what it lists.
@MainActor
protocol Finds: PageViewController {
    /// What it is, as in “Find in Album”. Nothing when there is nothing to look among.
    var findsIn: String? { get }
    func find(_ text: String)
}

/// Said quietly where the list would be.
@MainActor
func noneFound() -> NSView {
    let holder = NSView(), words = label("No matches", 13, .regular, .secondaryLabelColor)
    holder.add(words)
    activate(words.centerXAnchor.constraint(equalTo: holder.centerXAnchor), words.topAnchor.constraint(equalTo: holder.topAnchor, constant: 36))
    return holder
}
