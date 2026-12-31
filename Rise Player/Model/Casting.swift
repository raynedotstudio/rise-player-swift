import AppKit
import Combine

/// Plays on a television or speaker nearby instead of on this Mac.
@MainActor
final class Casting: ObservableObject {
    static let shared = Casting()

    struct Device: Equatable { let id, name: String }

    @Published private(set) var devices: [Device] = []
    @Published private(set) var isLooking = false
    @Published private(set) var isUnavailable = false
    private(set) var active: String?
    private var look: Int?
    /// Somebody has the list open.
    private var isWanted = false
    private var watches = false

    static func can(_ path: String?) -> Bool {
        guard let path else { return false }
        return (try? Core.call("desktop.casting.can", ["path": path])).flatMap(Core.object) as? Bool ?? false
    }

    /// Looks for as long as somebody wants to see the list.
    func start() {
        guard !isWanted else { return }
        isWanted = true
        if !watches {
            watches = true
            Desktop.on("casting") { [weak self] told in self?.seen(told) }
        }
        isUnavailable = false
        isLooking = true
        Task {
            let number = await Task.detached { (try? Core.call("desktop.casting.look")).flatMap(Core.object) as? Int }.value
            // The list may be shut, and even open again, by the time the search has begun.
            guard isWanted, look == nil else { return Self.end(look: number) }
            look = number
            isUnavailable = number == nil
            if number == nil { (isLooking, isWanted) = (false, false) }
        }
    }

    func finish() {
        isWanted = false
        isLooking = false
        Self.end(look: look)
        look = nil
    }

    private static func end(look: Int?) {
        guard let look else { return }
        Task.detached { _ = try? Core.call("desktop.casting.stopLooking", ["look": look]) }
    }

    private func seen(_ told: JSON) {
        guard let seen = told["seen"] as? JSON else { return }
        devices = (seen["devices"] as? [JSON] ?? []).compactMap { device in
            guard let id = device["id"] as? String, let name = device["name"] as? String else { return nil }
            return Device(id: id, name: name)
        }
        isLooking = seen["isLooking"] as? Bool ?? false
    }

    func cast(to device: Device) {
        guard let path = Player.shared.now?.path else { return }
        Task {
            let data = await Task.detached { try? Core.call("desktop.casting.cast", ["device": device.id, "path": path]) }.value
            let problem = data.flatMap(Core.object) as? JSON
            guard data != nil, problem == nil else {
                let isGone = problem?["problem"] as? String == "gone"
                return Notices.show("Couldn’t play on “\(device.name)”", isGone ? "Device unavailable." : problem?["detail"] as? String ?? "It didn’t take this file.", symbol: "exclamationmark.triangle")
            }
            active = device.id
            guard Player.shared.now?.path == path else { return stop() }
            Player.shared.cast(to: device.name)
            Notices.show("Playing on “\(device.name)”", Player.shared.now?.title ?? "", symbol: "tv")
        }
    }

    func stop() {
        ended()
        if Player.shared.castsTo != nil { Player.shared.cast(to: nil) }
    }

    func ended() {
        guard active != nil else { return }
        active = nil
        Task.detached { _ = try? Core.call("desktop.casting.stop") }
    }

    /// The same as the app quits, which leaves the device a moment to hear of it.
    func endNow() {
        guard active != nil else { return }
        active = nil
        let told = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? Core.call("desktop.casting.stop")
            told.signal()
        }
        _ = told.wait(timeout: .now() + 2)
    }
}
