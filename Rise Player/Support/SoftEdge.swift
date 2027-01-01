import AppKit
import CoreImage.CIFilterBuiltins

/// What goes by under the top of a page is more and more blurred and faint the further up it is, and there is no line where that begins.
/// Each part of it lies beside what it blurs, as the system blurs nothing but that.
@MainActor
final class SoftEdge {
    /// How far below what it is for it begins.
    static let reach: CGFloat = 34
    private let blurs: [NSView]
    private let veil = CAGradientLayer()
    private let top = Through()

    /// Lets everything through to the page.
    private final class Through: NSView {
        var changed: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        var moved: () -> Void = {}
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moved() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); changed() }
    }

    init() {
        // Each blurs what those under it have left, so they add up.
        blurs = ([1.2, 2.5, 5, 9] as [Float]).map { radius in
            let band = Through()
            band.wantsLayer = true
            band.layerUsesCoreImageFilters = true
            let blur = CIFilter.gaussianBlur()
            blur.radius = radius
            band.backgroundFilters = [blur]
            band.layer?.mask = CAGradientLayer()
            return band
        }
        top.layer = veil
        top.wantsLayer = true
        top.changed = { [weak self] in self?.paint() }
        // Which way is up depends on what it lies in.
        top.moved = { [weak self] in DispatchQueue.main.async { if let self { let frame = self.bounds; self.bounds = .zero; self.place(frame) } } }
        for part in parts { part.setAccessibilityElement(false) }
        for part in parts { part.alphaValue = 0; part.isHidden = true }
    }

    private var parts: [NSView] { blurs + [top] }

    /// Puts it over what it blurs, and under the words that are over it.
    func lay(in view: NSView, under header: NSView) { for part in parts { view.addSubview(part, positioned: .below, relativeTo: header) } }

    /// How much of it is seen.
    var level: CGFloat = 0 { didSet { if level != oldValue { for part in parts { part.alphaValue = level; part.isHidden = level == 0 } } } }

    func show(_ isIt: Bool, animated: Bool) {
        let wanted: CGFloat = isIt ? 1 : 0
        guard aim != wanted else { return }
        aim = wanted
        guard animated, Motion.isOn else {
            level = wanted
            // Also when it was on its way.
            parts.forEach { $0.alphaValue = wanted; $0.isHidden = !isIt }
            return
        }
        if isIt { parts.forEach { $0.isHidden = false } }
        Motion.run(0.2, { self.parts.forEach { $0.animator().alphaValue = wanted } }, then: { [weak self] in 
            guard let self, self.aim == wanted else { return }
            level = wanted
            parts.forEach { $0.isHidden = !isIt }
        })
    }

    private var aim: CGFloat = 0
    private var bounds = NSRect.zero

    /// Over the top of what it lies in, this far down.
    func place(_ frame: NSRect) {
        guard frame != bounds else { return }
        bounds = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let height = max(bounds.height, 1), soft = min(Self.reach * 2.2 / height, 0.9)
        for (place, band) in blurs.enumerated() {
            band.frame = frame
            guard let mask = band.layer?.mask as? CAGradientLayer else { continue }
            mask.frame = CGRect(origin: .zero, size: bounds.size)
            // From the lower end, where the faintest begins, each a little further up.
            let isDown = band.layer?.contentsAreFlipped() ?? false
            mask.startPoint = CGPoint(x: 0, y: isDown ? 1 : 0)
            mask.endPoint = CGPoint(x: 0, y: isDown ? 0 : 1)
            let from = CGFloat(place) / CGFloat(blurs.count) * soft
            mask.colors = [0, 0.3, 0.75, 1].map { NSColor.black.withAlphaComponent($0).cgColor }
            mask.locations = [0, 0.3, 0.65, 1].map { NSNumber(value: from + $0 * soft / 2) }
        }
        top.frame = frame
        CATransaction.commit()
        paint()
    }

    /// The colour the page has there, for the words over it to be read.
    var colour: NSColor? { didSet { if colour != oldValue { paint() } } }

    private func paint() {
        top.effectiveAppearance.performAsCurrentDrawingAppearance {
            let plain = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .black
            let page = colour?.usingColorSpace(.sRGB).flatMap { plain.blended(withFraction: $0.alphaComponent, of: $0.withAlphaComponent(1)) } ?? plain
            let most: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.72
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            veil.colors = [1, 0.92, 0.6, 0.22, 0].map { page.withAlphaComponent(most * $0).cgColor }
            veil.locations = [0, 0.35, 0.62, 0.84, 1]
            let isDown = veil.contentsAreFlipped()
            veil.startPoint = CGPoint(x: 0, y: isDown ? 0 : 1)
            veil.endPoint = CGPoint(x: 0, y: isDown ? 1 : 0)
            CATransaction.commit()
        }
    }
}
