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
    private static var kept: [String: NSImage] = [:]

    static func symbolName(_ id: String) -> String { symbols[id] ?? "folder" }

    static func colourful(_ id: String) -> NSImage? {
        let name = ["group:devices": "devices", "group:library": "library", "group:music": "music", "group:videos": "videolibrary"][id] ?? (id.hasPrefix("added:") ? "group" : id)
        guard !name.isEmpty else { return nil }
        if name == "explore", ExploreSource.shared.shown.count == 1 { return ExploreSource.shared.shown == [.spotify] ? picture("explore-spotify") : appleExplore }
        return picture(name)
    }

    /// Black or white, as Apple Music's is, so there is one for each look.
    private static let appleExplore: NSImage? = {
        guard let light = picture("explore-apple-music-light"), let dark = picture("explore-apple-music-dark") else { return nil }
        return NSImage(size: light.size, flipped: false) { bounds in
            (NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light).draw(in: bounds)
            return true
        }
    }()

    private static func picture(_ name: String) -> NSImage? {
        if let known = kept[name] { return known }
        let made = autoreleasepool { () -> NSImage? in
            guard let drawing = Bundle.main.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:)), drawing.size.width > 0 else { return nil }
            // As pixels, as what it is drawn from takes many times more. None is shown larger than this.
            let scale = 144 / max(drawing.size.width, drawing.size.height), size = NSSize(width: drawing.size.width * scale, height: drawing.size.height * scale)
            let made = NSImage.shared(Int(size.width.rounded()), Int(size.height.rounded())) { canvas in
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
                drawing.draw(in: NSRect(origin: .zero, size: size))
                NSGraphicsContext.restoreGraphicsState()
            }
            made?.size = drawing.size
            return made
        }
        kept[name] = made
        return made
    }

    static func image(_ id: String, symbol name: String? = nil, side: CGFloat = 18) -> NSImage? {
        if Settings.shared.bool("Hub.ColourfulIcons"), let picture = colourful(id)?.copy() as? NSImage {
            picture.size = NSSize(width: side, height: side)
            return picture
        }
        return NSImage(systemSymbolName: name ?? symbolName(id), accessibilityDescription: nil)
    }
}
