import AppKit

/// Bars that go up and down like a sound meter, as the mark of the song that plays. Core Animation moves
/// them, so they ask nothing of the main thread.
final class PlayingBars: NSView {
    // The loops are of different lengths, so that the bars never look in step.
    private static let loops: [(Double, [CGFloat])] = [
        (1.3, [0.45, 0.95, 0.6, 0.8, 0.4, 0.45]), (1.1, [0.8, 0.4, 1, 0.55, 0.9, 0.8]), (1.5, [0.55, 0.85, 0.35, 0.75, 1, 0.55]),
    ]
    private let bars = loops.map { _ in CALayer() }
    var isRunning = false { didSet { if isRunning != oldValue { move() } } }
    var colour: NSColor = .labelColor { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for bar in bars {
            bar.cornerRadius = 1.5
            bar.transform = CATransform3DMakeScale(1, 0.35, 1)
            layer?.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { bars.forEach { $0.backgroundColor = colour.cgColor } }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let height = min(bounds.height, 16)
        for (place, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: 3, height: height)
            bar.position = CGPoint(x: bounds.midX + CGFloat(place - 1) * 5, y: bounds.midY)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Animations end when a view leaves its window.
        move()
    }

    private func move() {
        for (bar, loop) in zip(bars, Self.loops) {
            bar.removeAllAnimations()
            guard isRunning, window != nil, Motion.isOn else { continue }
            let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
            animation.values = loop.1
            animation.duration = loop.0
            animation.repeatCount = .infinity
            bar.add(animation, forKey: "bars")
        }
    }
}
