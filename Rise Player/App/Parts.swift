import AppKit

extension Notification.Name {
    /// What the sidebar can show has changed: a device or a disc came or went, or a service was signed in to.
    static let placesChanged = Notification.Name("RisePlacesChanged")
}

/// Everything beyond the plain player is a part, which adds its own pages, commands and menu items here as
/// the app starts, before the menu bar and the window are made.
@MainActor
enum Parts {
    static func start() {
        SettingsPart.start()
        LibraryPart.start()
        PlayerPart.start()
        StreamingPart.start()
        ToolsPart.start()
    }
}

/// A page that a part brings.
struct CustomPage: Hashable {
    let id: String
    let title: String
    let symbol: String
    /// The name of its picture in Resources/Sidebar, for colourful icons.
    var colourful = ""
    let make: @MainActor () -> PageViewController

    static func == (a: CustomPage, b: CustomPage) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What the sidebar shows besides the library.
@MainActor
enum Places {
    static var explore: CustomPage? { didSet { told() } }
    static var devices: [CustomPage] = [] { didSet { if devices != oldValue { told() } } }
    static var discs: [CustomPage] = [] { didSet { if discs != oldValue { told() } } }

    private static func told() { NotificationCenter.default.post(name: .placesChanged, object: nil) }
}

/// Things that can be asked for by name, from a shortcut, a button on the controls or a menu. The names are
/// those of the core: its shortcuts and its transport buttons.
@MainActor
enum Commands {
    struct Command {
        let title: String
        let symbol: String
        let isAvailable: () -> Bool
        let isOn: () -> Bool
        /// Whether it turns something on and off.
        let isToggle: Bool
        let run: () -> Void
    }

    private(set) static var all: [String: Command] = [:]

    static func add(_ id: String, _ title: String, _ symbol: String, available: @escaping () -> Bool = { true },
                    on: (() -> Bool)? = nil, _ run: @escaping () -> Void) {
        all[id] = Command(title: title, symbol: symbol, isAvailable: available, isOn: on ?? { false }, isToggle: on != nil, run: run)
    }

    /// Whether there was such a command, and it could be used.
    @discardableResult
    static func run(_ id: String) -> Bool {
        guard let command = all[id], command.isAvailable() else { return false }
        command.run()
        return true
    }
}

/// Where parts add to menus. Each maker is asked every time its menu opens.
@MainActor
enum Menus {
    enum Place { case file, go, view, playback, help }

    private static var makers: [Place: [() -> [NSMenuItem]]] = [:]
    /// Where in the menu of songs, albums and videos: in it, or in one of the menus it opens.
    enum Part { case main, share, more }
    private static var forEntries: [(part: Part, make: ([Entry]) -> [NSMenuItem])] = []

    static func add(to place: Place, _ make: @escaping () -> [NSMenuItem]) { makers[place, default: []].append(make) }
    static func addForEntries(_ part: Part, _ make: @escaping ([Entry]) -> [NSMenuItem]) { forEntries.append((part, make)) }

    /// What the parts add there, each lot after a line.
    static func items(_ place: Place) -> [NSMenuItem] {
        (makers[place] ?? []).flatMap { make -> [NSMenuItem] in
            let items = make()
            return items.isEmpty ? [] : [.separator()] + items
        }
    }

    static func items(_ part: Part, for entries: [Entry]) -> [NSMenuItem] { forEntries.filter { $0.part == part }.flatMap { $0.make(entries) } }
}

/// A menu of the menu bar with its own items, and those of the parts after one of them.
@MainActor
final class GrowingMenu: NSObject, NSMenuDelegate {
    private static var kept: [GrowingMenu] = []
    private let place: Menus.Place
    private weak var before: NSMenuItem?
    private var added: [NSMenuItem] = []

    /// Without an item to come after they are at the end.
    static func grow(_ menu: NSMenu, _ place: Menus.Place, after before: NSMenuItem? = nil) {
        let made = GrowingMenu(place, before)
        kept.append(made)
        menu.delegate = made
        made.menuNeedsUpdate(menu)
    }

    private init(_ place: Menus.Place, _ before: NSMenuItem?) {
        self.place = place
        self.before = before
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        added.forEach { if $0.menu === menu { menu.removeItem($0) } }
        added = Menus.items(place)
        if menu.items.isEmpty, added.first?.isSeparatorItem == true { added.removeFirst() }
        let start = before.map { menu.index(of: $0) + 1 } ?? menu.items.count
        for (place, item) in added.enumerated() { menu.insertItem(item, at: start + place) }
    }
}
