import AppKit

/// The pages of the sidebar and the groups they are in. The core reads, keeps and changes it.
struct SidebarEntry: Codable, Equatable {
    var id: String
    var visible: Bool
    var group: Group?

    struct Group: Codable, Equatable {
        var showHeader: Bool
        var collapsible: Bool
        var expanded: Bool
        var name: String?
        var items: [SidebarEntry]
    }
}

@MainActor
enum SidebarLayout {
    static let key = "Player.SidebarLayout"

    static func read() -> [SidebarEntry] {
        (try? Core.decode([SidebarEntry].self, Core.call("settings.readSidebar", ["text": Settings.shared.string(key)]))) ?? []
    }

    static func json(_ layout: [SidebarEntry]) -> Any {
        (try? JSONEncoder().encode(layout)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
    }

    static func keep(_ layout: [SidebarEntry]) {
        guard let text = (try? Core.call("settings.formatSidebar", ["layout": json(layout)])).flatMap(Core.object) as? String else { return }
        Settings.shared.set(key, text)
    }

    /// Has the core change it, and keeps what comes of that. Null when that can't be done.
    @discardableResult
    private static func change(_ method: String, _ layout: [SidebarEntry], _ args: JSON) -> [SidebarEntry]? {
        var args = args
        args["stored"] = json(layout)
        guard let new = try? Core.decode([SidebarEntry]?.self, Core.call(method, args)) else { return nil }
        return new
    }

    /// `top`, `up`, `down`, `bottom` or `hide`.
    static func edit(_ layout: [SidebarEntry], _ id: String, _ edit: String) -> [SidebarEntry]? { change("settings.editSidebar", layout, ["id": id, "edit": edit]) }

    /// No group is the sidebar itself, and nothing before it is the end.
    static func place(_ layout: [SidebarEntry], _ id: String, in group: String, before: String?) -> [SidebarEntry]? {
        change("settings.placeInSidebar", layout, ["id": id, "group": group, "before": before ?? NSNull()])
    }

    static func add(_ layout: [SidebarEntry], group name: String) -> [SidebarEntry]? { change("settings.addSidebarGroup", layout, ["name": name]) }
    static func rename(_ layout: [SidebarEntry], _ id: String, to name: String) -> [SidebarEntry]? { change("settings.renameSidebarGroup", layout, ["id": id, "name": name]) }
    static func remove(_ layout: [SidebarEntry], group id: String) -> [SidebarEntry]? { change("settings.removeSidebarGroup", layout, ["id": id]) }

    static func change(_ id: String, in layout: [SidebarEntry], _ change: (inout SidebarEntry) -> Void) -> [SidebarEntry] {
        layout.map { entry in
            var entry = entry
            if entry.id == id { change(&entry) }
            if let items = entry.group?.items { entry.group?.items = Self.change(id, in: items, change) }
            return entry
        }
    }

    static func find(_ id: String, in layout: [SidebarEntry]) -> SidebarEntry? {
        for entry in layout {
            if entry.id == id { return entry }
            if let found = entry.group.flatMap({ find(id, in: $0.items) }) { return found }
        }
        return nil
    }

    /// Those it stands with, and its place among them.
    static func siblings(of id: String, in layout: [SidebarEntry]) -> (all: [SidebarEntry], place: Int)? {
        if let place = layout.firstIndex(where: { $0.id == id }) { return (layout, place) }
        for entry in layout { if let found = entry.group.flatMap({ siblings(of: id, in: $0.items) }) { return found } }
        return nil
    }

    /// The group it is in, or nothing where it stands in the sidebar itself.
    static func parent(of id: String, in layout: [SidebarEntry]) -> String { groups(layout).first { $0.group?.items.contains { $0.id == id } == true }?.id ?? "" }

    /// Every group, with those in others after the one they are in.
    static func groups(_ layout: [SidebarEntry]) -> [SidebarEntry] { layout.flatMap { entry in entry.group.map { [entry] + groups($0.items) } ?? [] } }

    static func title(_ entry: SidebarEntry) -> String {
        entry.group?.name ?? ["home": "Home", "explore": "Explore", "search": "Search", "playlists": "Playlists", "songs": "Songs", "albums": "Albums", "artists": "Artists",
                              "videos": "All Videos", "devices": "Connected Devices", "cd": "Audio CD", "dvd": "DVD or Blu-ray", "group:devices": "Devices",
                              "group:library": "Library", "group:music": "Music", "group:videos": "Videos"][entry.id] ?? entry.id
    }

    /// Over the window it is asked for in: that of the settings, or the one with the sidebar, which changes beside it.
    static func customise() {
        let settings = SettingsWindow.window
        guard let window = (settings?.isKeyWindow == true ? settings : nil) ?? RootViewController.current?.view.window, window.attachedSheet == nil else { return }
        window.contentViewController?.presentAsSheet(CustomiseSidebar())
    }
}

/// The pictures of the pages: symbols, or the coloured ones for whoever likes those.
@MainActor
enum SidebarIcon {
    private static let symbols = ["home": "house", "explore": "safari", "search": "magnifyingglass", "playlists": "music.note.list", "songs": "music.note", "albums": "square.stack",
                                  "artists": "music.microphone", "videos": "film", "devices": "externaldrive", "cd": "opticaldisc", "dvd": "opticaldisc", "favourites": "star",
                                  "settings": "gearshape", "profile": "person.crop.circle", "group:devices": "externaldrive", "group:library": "books.vertical", "group:music": "music.note", "group:videos": "film.stack"]
    static func symbolName(_ id: String) -> String { symbols[id] ?? "folder" }

    /// A symbol and the colours of its tile, from the top down.
    private struct Tile { let symbol: String, top: Int, bottom: Int }
    private static let tiles: [String: Tile] = [
        "home": .init(symbol: "house.fill", top: 0xFF9F45, bottom: 0xF2700D), "explore": .init(symbol: "safari.fill", top: 0x33C9B7, bottom: 0x0E9488),
        "explore-apple": .init(symbol: "safari.fill", top: 0xFF6B7F, bottom: 0xF2304B), "explore-spotify": .init(symbol: "safari.fill", top: 0x35CF6B, bottom: 0x159947),
        "search": .init(symbol: "magnifyingglass", top: 0x4DA8FF, bottom: 0x0A6FE8), "playlists": .init(symbol: "music.note.list", top: 0xC07BF5, bottom: 0x8E44DB),
        "library": .init(symbol: "books.vertical.fill", top: 0xC99A6B, bottom: 0x96683D), "music": .init(symbol: "music.quarternote.3", top: 0xFF6F91, bottom: 0xEB2F5B),
        "songs": .init(symbol: "music.note", top: 0xFF7AB8, bottom: 0xE93A8C), "artists": .init(symbol: "music.microphone", top: 0xFF8A70, bottom: 0xE8482C),
        "albums": .init(symbol: "square.stack.fill", top: 0xE77BE3, bottom: 0xB63FB8), "videos": .init(symbol: "film.fill", top: 0x8C83FF, bottom: 0x5A4BE0),
        "videolibrary": .init(symbol: "play.rectangle.fill", top: 0x6F8BFF, bottom: 0x3C55D9), "devices": .init(symbol: "externaldrive.fill", top: 0x8FA3B5, bottom: 0x5B6F82),
        "cd": .init(symbol: "opticaldisc.fill", top: 0x45BFE0, bottom: 0x1789AE),
        "dvd": .init(symbol: "opticaldisc.fill", top: 0x7B8CDE, bottom: 0x4656B0), "favourites": .init(symbol: "star.fill", top: 0xFFC233, bottom: 0xE89400),
        "group": .init(symbol: "folder.fill", top: 0x62BDF5, bottom: 0x2389D0), "profile": .init(symbol: "person.fill", top: 0x5FA8F5, bottom: 0x2C6FD1),
        "settings": .init(symbol: "gearshape.fill", top: 0xA2A2A9, bottom: 0x6C6C73),
    ]
    private static var kept: [String: NSImage] = [:]

    /// As large as “Sidebar icon size” in System Settings asks for.
    static func side(_ style: NSTableView.RowSizeStyle) -> CGFloat { style == .small ? 16 : style == .large ? 24 : 20 }

    /// The system's own symbol in white on a tile, as in System Settings.
    static func colourful(_ id: String) -> NSImage? {
        var name = ["group:devices": "devices", "group:library": "library", "group:music": "music", "group:videos": "videolibrary"][id] ?? (id.hasPrefix("added:") ? "group" : id)
        if name == "explore", ExploreSource.shared.shown.count == 1 { name = ExploreSource.shared.shown == [.spotify] ? "explore-spotify" : "explore-apple" }
        if let known = kept[name] { return known }
        guard let tile = tiles[name] else { return nil }
        let made = draw(tile)
        kept[name] = made
        return made
    }

    /// Where in its picture a symbol has anything, at the size it is drawn from.
    private static func ink(_ name: String) -> NSRect {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 64, weight: .semibold)) else { return .zero }
        let wide = Int(symbol.size.width.rounded(.up)), high = Int(symbol.size.height.rounded(.up))
        guard let canvas = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return NSRect(origin: .zero, size: symbol.size) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
        symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
        NSGraphicsContext.restoreGraphicsState()
        guard let dots = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return NSRect(origin: .zero, size: symbol.size) }
        var (left, right, top, low) = (wide, -1, high, -1)
        for y in 0..<high { for x in 0..<wide where dots[y * wide + x] > 100 { (left, right, top, low) = (min(left, x), max(right, x), min(top, y), max(low, y)) } }
        guard right >= left else { return NSRect(origin: .zero, size: symbol.size) }
        return NSRect(x: left, y: high - 1 - low, width: right - left + 1, height: low - top + 1)
    }

    /// Drawn anew for each size that it is shown at, so that it is sharp at all of them.
    private static func draw(_ tile: Tile) -> NSImage {
        let top = NSColor(rgb: tile.top), bottom = NSColor(rgb: tile.bottom), ink = ink(tile.symbol)
        return NSImage(size: NSSize(width: 32, height: 32), flipped: false) { bounds in
            let side = bounds.width, box = bounds.insetBy(dx: side * 0.02, dy: side * 0.02), corners = side * 0.24
            let shape = NSBezierPath(roundedRect: box, xRadius: corners, yRadius: corners)
            NSGradient(starting: top, ending: bottom)?.draw(in: shape, angle: -90)
            // The needle of a compass and the sign on a screen are their first parts, and would be lost in what is as white as they are.
            let colours: [NSColor] = ["safari.fill", "play.rectangle.fill"].contains(tile.symbol) ? [bottom, .white] : [.white]
            let config = NSImage.SymbolConfiguration(pointSize: 64, weight: .semibold).applying(.init(paletteColors: colours))
            guard let symbol = NSImage(systemSymbolName: tile.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return true }
            // What is drawn of it goes to the middle, and not the room a symbol keeps around that, which differs from one to the next.
            let scale = side * 0.72 / max(ink.width, ink.height, 1)
            symbol.draw(in: NSRect(x: bounds.midX - ink.midX * scale, y: bounds.midY - ink.midY * scale, width: symbol.size.width * scale, height: symbol.size.height * scale))
            return true
        }
    }

    static func image(_ id: String, symbol name: String? = nil, side: CGFloat = 18) -> NSImage? {
        if Settings.shared.bool("Hub.ColourfulIcons"), let picture = colourful(id)?.copy() as? NSImage {
            picture.size = NSSize(width: side, height: side)
            return picture
        }
        return NSImage(systemSymbolName: name ?? symbolName(id), accessibilityDescription: nil)
    }
}
