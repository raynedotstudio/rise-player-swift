import AppKit

/// What the wheel or two fingers do over what plays: the volume, going back and forth, or nothing.
@MainActor
enum Wheel {
    private static var moved = CGFloat(0)
    private static var last = Date.distantPast

    static func turned(_ event: NSEvent) {
        let does = Settings.shared.string("Player.Wheel")
        // What is left of a flick is not the listener's hand any more.
        guard does != "Nothing", event.momentumPhase.isEmpty else { return }
        if Date().timeIntervalSince(last) > 0.4 { moved = 0 }
        last = Date()
        var up = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? -event.scrollingDeltaX : event.scrollingDeltaY
        if event.isDirectionInvertedFromDevice { up = -up }
        // A wheel comes in notches, a trackpad in points.
        moved += event.hasPreciseScrollingDeltas ? up / (does == "Skip" ? 40 : 14) : up.sign == .minus ? -1 : up == 0 ? 0 : 1
        while abs(moved) >= 1 {
            let isUp = moved > 0
            moved -= isUp ? 1 : -1
            does == "Skip" ? Player.shared.skip(forward: isUp) : Player.shared.nudgeVolume(up: isUp)
        }
    }
}
