import AppKit
import Combine

/// The televisions and speakers nearby, which are looked for as long as the menu is open.
@MainActor
final class CastMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Play On")
    private var follow: Set<AnyCancellable> = []
    /// A menu does not keep its delegate, and it is gone once another is made.
    private static var last: CastMenu?

    /// The button it came out of, for Apple's list to come out of too.
    private weak var button: NSView?

    init(from button: NSView? = nil) {
        self.button = button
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

    /// Somewhere else than on this Mac, or not where the Mac itself plays.
    static var isElsewhere: Bool { Player.shared.castsTo != nil || Player.shared.online.playsOn != nil }

    /// Apple's list, at the middle of the window when no button opened this menu.
    private func airPlay() { (button ?? RootViewController.current?.view).map { AirPlay.shared.choose(from: $0) } }

    private func fill() {
        menu.removeAllItems()
        let casting = Casting.shared, player = Player.shared, online = player.online
        let isOnline = online.service != nil, isHere = !Self.isElsewhere && !AirPlay.shared.isHeard
        // Back to this Mac first, from wherever it is.
        let here = { (act: @escaping () -> Void) in {
            casting.stop()
            if online.playsOn != nil, let mac = online.devices.first(where: \.isHere) { online.play(on: mac) }
            act()
        } }
        menu.addItem(.sectionHeader(title: "This Mac"))
        let chosen = Settings.shared.string("Player.AudioDevice"), follows = chosen.isEmpty || chosen == "auto", usual = MacOutputs.usual
        if !isOnline { menu.addItem(ActionItem("Follow System", "macbook.and.iphone", on: isHere && follows, handler: here { Settings.shared.set("Player.AudioDevice", "") })) }
        for device in MacOutputs.all {
            menu.addItem(ActionItem(device.name, device.symbol, on: isHere && (isOnline ? device.id == usual : device.engineName == chosen), handler: here {
                if isOnline { MacOutputs.use(device) } else { Settings.shared.set("Player.AudioDevice", device.engineName) }
            }))
        }
        let hint = { [menu] (words: String) in menu.addItem(NSMenuItem(title: words, action: nil, keyEquivalent: "").enabled(false)) }
        if online.service == .spotify {
            menu.addItem(.sectionHeader(title: "Spotify Connect"))
            let others = online.devices.filter { !$0.isHere }
            for device in others { menu.addItem(ActionItem(device.name, device.symbol, on: device.isActive) { online.play(on: device) }) }
            if others.isEmpty { hint("Open Spotify on Another Device to See It Here") }
        } else if Casting.can(player.now?.path) || player.castsTo != nil {
            menu.addItem(.sectionHeader(title: "TVs and Speakers Nearby"))
            for device in casting.devices { menu.addItem(ActionItem(device.name, "tv", on: casting.active == device.id) { casting.cast(to: device) }) }
            let words = casting.isUnavailable ? "Device Discovery Unavailable" : casting.isLooking ? "Looking for Devices…" : casting.devices.isEmpty ? "No Devices Found" : ""
            if !words.isEmpty { hint(words) }
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("AirPlay…", "airplayaudio", on: AirPlay.shared.isHeard) { [weak self] in self?.airPlay() })
    }

    func menuWillOpen(_ menu: NSMenu) {
        if Casting.can(Player.shared.now?.path) { Casting.shared.start() }
        // Told while the menu has the run loop to itself.
        Casting.shared.objectWillChange.map { _ in () }.merge(with: NotificationCenter.default.publisher(for: .spotifyDevicesChanged).map { _ in () }).sink { [weak self] in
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
