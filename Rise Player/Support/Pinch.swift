import AppKit

/// Two fingers on the trackpad that make what a page shows larger or smaller, a step at a time. The trackpad gives a tick with each.
@MainActor
final class Pinch {
    /// How far the fingers go for a step. To twice the distance is 1.
    private static let step: CGFloat = 0.24
    private var way: CGFloat = 0

    /// `zoom` says whether there was a step to take.
    func take(_ event: NSEvent, _ zoom: (Int) -> Bool) { take(event.magnification, begins: event.phase.contains(.began) || event.phase.contains(.mayBegin), zoom) }

    func take(_ magnification: CGFloat, begins: Bool, _ zoom: (Int) -> Bool) {
        if begins { way = 0 }
        way += magnification
        guard abs(way) >= Self.step else { return }
        if zoom(way > 0 ? 1 : -1) {
            way = 0
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        } else {
            // At the end, so that turning back is felt at once.
            way = way > 0 ? Self.step : -Self.step
        }
    }
}
