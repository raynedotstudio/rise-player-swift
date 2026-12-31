import AppKit

/// Looks that move with the music need to hear it, and macOS asks the listener for that. So nothing
/// listens until they have chosen such a look, although the core's setting has the glow doing so.
@MainActor
enum Hearing {
    private static let name = "hearing"
    static var isWanted: Bool { Settings.shared.view(name) == "yes" }

    static func want() {
        guard !isWanted else { return }
        Settings.shared.keep(view: name, "yes")
        NotificationCenter.default.post(name: .settingChanged, object: "Look.Glow")
    }

    static var glow: String {
        let chosen = Settings.shared.string("Look.Glow")
        return chosen == "Beat" && !isWanted ? "Steady" : chosen
    }
}
