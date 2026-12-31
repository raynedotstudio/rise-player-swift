import AppKit
import Combine

/// The televisions and speakers nearby, which are looked for as long as the menu is open.
@MainActor
final class CastMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Play On")
    private var follow: Set<AnyCancellable> = []
    /// A menu does not keep its delegate, and it is gone once another is made.
    private static var last: CastMenu?

    override init() {
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        Self.last = self
        fill()
    }

    static var item: NSMenuItem {
        let item = NSMenuItem(title: "Play On", action: nil, keyEquivalent: "")
        item.image = symbol("tv.badge.wifi", 13)
        item.submenu = CastMenu().menu
        return item.enabled(Commands.all["cast"]?.isAvailable() ?? false)
    }

    private func fill() {
        menu.removeAllItems()
        let casting = Casting.shared, player = Player.shared
        menu.addItem(ActionItem("This Mac", "laptopcomputer", on: player.castsTo == nil) { casting.stop() })
        casting.devices.forEach { device in menu.addItem(ActionItem(device.name, "tv", on: casting.active == device.id) { casting.cast(to: device) }) }
        let words = casting.isUnavailable ? "Device discovery unavailable" : casting.isLooking ? "Looking for Devices…" : casting.devices.isEmpty ? "No Devices Found Nearby" : ""
        if !words.isEmpty {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: words, action: nil, keyEquivalent: "").enabled(false))
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        Casting.shared.start()
        // Told while the menu has the run loop to itself.
        Casting.shared.objectWillChange.sink { [weak self] in
            RunLoop.main.perform(inModes: [.eventTracking, .default]) { MainActor.assumeIsolated { self?.fill() } }
        }.store(in: &follow)
    }

    func menuDidClose(_ menu: NSMenu) {
        follow = []
        Casting.shared.finish()
    }

    func popUp() {
        guard let view = RootViewController.current?.view else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.midX - 90, y: view.bounds.midY), in: view)
    }
}
