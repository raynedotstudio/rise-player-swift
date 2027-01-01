import AppKit

/// What can be done with a page, as items of the window's own toolbar. Each belongs to the page that made it, and goes with it.
@MainActor
enum PageTools {
    private static var made = 0

    /// Every item has a name of its own, as the toolbar tells them apart by that.
    fileprivate static func name(_ title: String) -> NSToolbarItem.Identifier {
        made += 1
        return NSToolbarItem.Identifier("Page.\(title).\(made)")
    }

    static func dress(_ item: NSToolbarItem, _ title: String, _ name: String, help: String? = nil) {
        item.label = title
        item.paletteLabel = title
        item.toolTip = help ?? title
        item.image = NSImage(systemSymbolName: name, accessibilityDescription: title)
        item.isBordered = true
    }
}

/// A button in the toolbar.
final class ToolItem: NSToolbarItem {
    private var handler: () -> Void = {}

    convenience init(_ title: String, _ name: String, help: String? = nil, _ handler: @escaping () -> Void) {
        self.init(itemIdentifier: PageTools.name(title))
        self.handler = handler
        PageTools.dress(self, title, name, help: help)
        target = self
        action = #selector(pressed)
    }

    @objc func pressed() { handler() }
}

/// A button in the toolbar that opens a menu, whose items are made as it opens.
final class ToolMenu: NSMenuToolbarItem, NSMenuDelegate {
    private var make: () -> [NSMenuItem] = { [] }

    convenience init(_ title: String, _ name: String, help: String? = nil, _ items: @escaping () -> [NSMenuItem]) {
        self.init(itemIdentifier: PageTools.name(title))
        make = items
        PageTools.dress(self, title, name, help: help)
        showsIndicator = false
        menu = NSMenu(title: title)
        menu.autoenablesItems = false
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        make().forEach(menu.addItem)
    }
}

/// One choice out of a few, which becomes a menu where there is no room for them side by side.
@MainActor
final class ToolChoice: NSObject {
    let item: NSToolbarItemGroup
    private let chosen: (Int) -> Void

    init(_ title: String, _ choices: [(title: String, symbol: String?)], chosen: @escaping (Int) -> Void) {
        self.chosen = chosen
        let images = choices.compactMap { choice in choice.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: choice.title) } }
        let titles = choices.map(\.title), id = PageTools.name(title), pressed = #selector(pressed)
        item = images.count == choices.count ? NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne, labels: titles, target: nil, action: pressed)
            : NSToolbarItemGroup(itemIdentifier: id, titles: titles, selectionMode: .selectOne, labels: titles, target: nil, action: pressed)
        super.init()
        item.target = self
        item.label = title
        item.paletteLabel = title
        item.toolTip = title
        item.controlRepresentation = .automatic
    }

    var selected: Int {
        get { item.selectedIndex }
        set { item.selectedIndex = newValue }
    }

    @objc private func pressed() { chosen(item.selectedIndex) }
}
