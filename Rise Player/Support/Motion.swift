import AppKit

/// Whether things move: the listener's setting, unless the Mac is asked to reduce motion.
@MainActor
enum Motion {
    static var isOn: Bool { Settings.shared.bool("Look.Animations") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Animates what `changes` does through animators, or does it at once.
    static func run(_ seconds: Double, _ changes: () -> Void, then: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = isOn ? seconds : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            changes()
        }, completionHandler: { MainActor.assumeIsolated { then?() } })
    }
}
