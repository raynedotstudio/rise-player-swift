import AppKit
import AVKit
import os

/// The speakers and televisions that Apple's own AirPlay list connects this app to, as the one in Music does for Music. The rest of the Mac goes on playing where it did.
///
/// An app can't look for them or choose one by itself: only the system's list can. What it chose holds for all that is played with AVFoundation here, which is what mpv then plays through.
@MainActor
final class AirPlay: NSObject, AVRoutePickerViewDelegate {
    static let shared = AirPlay()

    /// What it is connected to, by name. Empty while it plays on this Mac.
    private(set) var names: [String] = []
    var isOn: Bool { !names.isEmpty }
    /// What mpv plays through then. Without a device, AVFoundation goes where the list says.
    static let engineName = "avfoundation/"

    /// It is connected, and what plays goes there. Spotify plays from a program of its own, which has to be brought there.
    var isHeard: Bool { isOn && (Player.shared.online.service != .spotify || relay.isCarrying) }
    var name: String? { isHeard ? names.formatted(.list(type: .and)) : nil }

    /// The list is open, so that the controls it came out of stay.
    private(set) var isOpen = false
    private var picker: AVRoutePickerView?
    private var context: NSObject?
    private var place: Int64?
    private static let log = Logger(subsystem: "studio.rayne.rise.player", category: "airplay")

    // MARK: Spotify

    private let relay = Relay()
    private var watch: Timer?
    private var hasTold = false
    /// How many milliseconds Spotify is ahead of what is heard.
    var behind: Int64 { Int64(relay.behind * 1000) }
    /// The listener paused or went elsewhere, and doesn't want to hear the rest first.
    func drop() { if relay.isCarrying { relay.drop() } }

    private func carry() {
        let online = Player.shared.online
        guard isOn, online.service == .spotify, online.playsOn == nil else { return relay.follow(nil) }
        relay.follow(Relay.child(named: "soloist"))
        guard !hasTold, Player.shared.isPlaying, !Player.shared.isBusy, let since = relay.silentSince, since.timeIntervalSinceNow < -8 else { return }
        hasTold = true
        Self.log.error("Only silence comes from Spotify, so it may not be listened to.")
        Notices.show("Spotify can’t use AirPlay yet", "Allow Rise Player under System Audio Recording Only in Privacy & Security, then play the song again.", symbol: "airplayaudio", action: "Open Settings") {
            Links.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")
        }
    }

    private func watchSpotify() {
        watch?.invalidate()
        watch = nil
        relay.changed = { MainActor.assumeIsolated {
            Player.shared.relayChanged()
            NotificationCenter.default.post(name: .outputsChanged, object: nil)
        } }
        if isOn {
            hasTold = false
            watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { AirPlay.shared.carry() } }
            watch?.tolerance = 0.1
        }
        carry()
    }

    // MARK: The list

    /// Opens the system's list at a view.
    func choose(from view: NSView) {
        follow()
        picker?.removeFromSuperview()
        // Beside the button, as what lies in one isn't pressed. Without one the list comes out of the middle.
        let isButton = view is NSButton, home = isButton ? view.superview ?? view : view
        let picker = AVRoutePickerView(frame: isButton ? home.convert(view.bounds, from: view) : NSRect(x: view.bounds.midX - 15, y: view.bounds.midY - 15, width: 30, height: 30))
        picker.isRoutePickerButtonBordered = false
        picker.delegate = self
        // Only the list is the system's. The button under it stays as the others beside it are.
        picker.alphaValue = 0
        home.addSubview(picker, positioned: .below, relativeTo: nil)
        picker.layoutSubtreeIfNeeded()
        self.picker = picker
        guard picker.accessibilityPerformPress() else {
            Self.log.error("The system's AirPlay list did not open.")
            return Links.open("x-apple.systempreferences:com.apple.Sound-Settings.extension")
        }
    }

    nonisolated func routePickerViewWillBeginPresentingRoutes(_ view: AVRoutePickerView) { MainActor.assumeIsolated { isOpen = true } }
    nonisolated func routePickerViewDidEndPresentingRoutes(_ view: AVRoutePickerView) {
        MainActor.assumeIsolated {
            isOpen = false
            picker?.removeFromSuperview()
            picker = nil
            look()
        }
    }

    // MARK: What was chosen

    /// The system tells an app nothing of this officially on the Mac, so each part is asked for first, and does without when it is not there.
    private func follow() {
        guard context == nil, let kind = NSClassFromString("AVOutputContext") as? NSObject.Type else { return }
        let shared = NSSelectorFromString("defaultSharedOutputContext")
        guard kind.responds(to: shared), let context = kind.perform(shared)?.takeUnretainedValue() as? NSObject else { return Self.log.error("The system doesn't say where AirPlay goes.") }
        self.context = context
        let center = NotificationCenter.default
        for name in ["AVOutputContextOutputDevicesDidChangeNotification", "AVOutputContextOutputDeviceDidChangeNotification"] {
            center.addObserver(self, selector: #selector(changed), name: .init(name), object: nil)
        }
        center.addObserver(self, selector: #selector(begins), name: .init("AVOutputContextDestinationChangeInitiatedNotification"), object: nil)
    }

    // Told on any thread, and several times for each change.
    @objc private nonisolated func changed() { DispatchQueue.main.async { MainActor.assumeIsolated { self.later() } } }
    @objc private nonisolated func begins() { DispatchQueue.main.async { MainActor.assumeIsolated { self.place = Player.shared.position } } }

    private var waiting: DispatchWorkItem?
    private func later() {
        waiting?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func look() {
        guard let context, context.responds(to: NSSelectorFromString("outputDevices")) else { return }
        let devices = context.value(forKey: "outputDevices") as? [NSObject] ?? []
        let found = devices.map { $0.responds(to: NSSelectorFromString("name")) ? $0.value(forKey: "name") as? String ?? "AirPlay" : "AirPlay" }
        guard found != names else { return }
        let wasOn = isOn
        names = found
        // Spotify may be playing on another of its devices, and now it is to be heard here.
        let online = Player.shared.online
        if !wasOn, online.playsOn != nil, let mac = online.devices.first(where: \.isHere) { online.play(on: mac) }
        watchSpotify()
        Self.log.notice("AirPlay goes to \(found.count) devices, and the service is \(Player.shared.online.service.map { "\($0)" } ?? "none", privacy: .public).")
        Player.shared.airPlayChanged(from: place ?? Player.shared.position, switched: wasOn != isOn)
        place = nil
        NotificationCenter.default.post(name: .outputsChanged, object: nil)
    }

    // MARK: How loud they are

    private func can(_ name: String) -> Bool {
        let ask = NSSelectorFromString(name)
        guard let context, context.responds(to: ask) else { return false }
        return unsafeBitCast(context.method(for: ask), to: (@convention(c) (NSObject, Selector) -> Bool).self)(context, ask)
    }

    /// From 0 to 100, and nil for one that has no volume.
    var percent: Int? {
        let ask = NSSelectorFromString("volume")
        guard can("canSetVolume"), let context, context.responds(to: ask) else { return nil }
        return Int((unsafeBitCast(context.method(for: ask), to: (@convention(c) (NSObject, Selector) -> Float).self)(context, ask) * 100).rounded())
    }

    func set(_ percent: Int) {
        let tell = NSSelectorFromString("setVolume:")
        guard can("canSetVolume"), let context, context.responds(to: tell) else { return }
        unsafeBitCast(context.method(for: tell), to: (@convention(c) (NSObject, Selector, Float) -> Void).self)(context, tell, Float(min(max(percent, 0), 100)) / 100)
    }

    var isMuted: Bool { can("isMuted") }

    func mute(_ on: Bool) {
        let tell = NSSelectorFromString("setMuted:")
        guard can("canMute"), let context, context.responds(to: tell) else { return }
        unsafeBitCast(context.method(for: tell), to: (@convention(c) (NSObject, Selector, Bool) -> Void).self)(context, tell, on)
    }
}

extension Notification.Name {
    /// What is heard goes somewhere else now.
    static let outputsChanged = Notification.Name("RiseOutputsChanged")
}

/// Opens Apple's own AirPlay list, as in Music. For Spotify it has the listener's other Spotify devices too, and a secondary click shows everything else there is to play on.
final class DeviceButton: IconButton {
    init(side: CGFloat, points: CGFloat) {
        super.init("airplayaudio", "AirPlay", side: side, points: points) {}
        secondary = { [weak self] in CastMenu(from: self).menu }
    }

    required init?(coder: NSCoder) { fatalError() }
    override func pressed() {
        guard Player.shared.online.service == .spotify else { return AirPlay.shared.choose(from: self) }
        // Out of the player at the foot of a window it goes up.
        let isLow = convert(bounds, to: nil).midY < (window?.contentView?.bounds.height ?? 0) / 2
        CastMenu(from: self).menu.drop(from: self, above: isLow)
    }

    func refresh() {
        let name = Player.shared.elsewhere
        isOn = name != nil
        hint = name.map { "Playing on \($0)" } ?? (Player.shared.online.service == .spotify ? "Choose where to play" : "AirPlay")
    }
}
