import Foundation

/// How much the app gives up to save memory, as the core plans it for the setting and this Mac.
struct Performance: Decodable {
    var name: String
    var closesPages: Bool
    var pagesKept: Int
    /// How many pixels of covers are kept, at 4 bytes each.
    var coverPixelsKept: Int
    var playsMotionArt: Bool

    static var plan: Performance {
        let args = ["choice": Settings.shared.string("App.Performance")]
        return (try? Core.decode(Performance.self, Core.call("settings.performance", args)))
            ?? Performance(name: "Balanced", closesPages: true, pagesKept: 3, coverPixelsKept: 4_000_000, playsMotionArt: true)
    }

    /// The Mac's covers are read larger than those of Windows, so there is room for as many of them.
    var coverBytes: Int { coverPixelsKept * 4 * 5 }
}
