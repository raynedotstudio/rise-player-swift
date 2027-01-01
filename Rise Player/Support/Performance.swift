import AppKit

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

    /// What is kept of covers that are not on the screen, a few screens of them: with less, each is read again whenever it comes back. Most Macs have the memory for the largest plan, which is no reason to take it unasked.
    var coverBytes: Int { min(coverPixelsKept * 4, Settings.shared.string("App.Performance") == "Maximum" ? .max : 64 << 20) }
}

/// What was freed stays with the app until the system is told that it can have it, which comes to as much again as is in use.
@MainActor
enum Spare {
    private static var waiting: DispatchWorkItem?
    private static var pressure: DispatchSourceMemoryPressure?

    static func start() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { Artwork.shared.forgetPictures(); giveBack(after: 0) } }
        source.resume()
        pressure = source
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Artwork.shared.rest(true); giveBack() } }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Artwork.shared.rest(false) }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { giveBack() } }
    }

    /// Once things have settled, as what is on its way out is let go of a moment later.
    static func giveBack(after seconds: Double = 1.5) {
        waiting?.cancel()
        let work = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
        waiting = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
