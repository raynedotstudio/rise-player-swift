import AppKit

/// Goes on past one of its sides with what is in it the other way round, as Apple has pictures go on under a sidebar.
/// What moves in it moves there too. Nothing is drawn twice: the system shows the same layers again.
final class MirrorView: NSView {
    enum Side { case left, right }
    private let side: Side

    init(past side: Side) {
        self.side = side
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func makeBackingLayer() -> CALayer { CAReplicatorLayer() }

    /// Whether there is anything beside it to go on under.
    var isOn = false { didSet { if isOn != oldValue { needsLayout = true } } }

    override func layout() {
        super.layout()
        guard let layer = layer as? CAReplicatorLayer else { return }
        layer.masksToBounds = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.instanceCount = isOn ? 2 : 1
        // It turns about the point the layer is held by, and then goes over to the side. Half a point over, or the seam
        // would be seen between two pixels.
        let held = layer.anchorPoint.x * bounds.width, way = side == .left ? 0.5 - 2 * held : 2 * (bounds.width - held) - 0.5
        layer.instanceTransform = CATransform3DConcat(CATransform3DMakeScale(-1, 1, 1), CATransform3DMakeTranslation(way, 0, 0))
        CATransaction.commit()
    }
}
