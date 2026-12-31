import AppKit

/// The symbol of what was just done, which is there for a moment in the middle of a video.
final class ActionFlash: NSView {
    private let plate = FillView(.black.withAlphaComponent(0.55), corners: 36)
    private let picture = NSImageView()
    private var turn = 0

    init() {
        super.init(frame: .zero)
        add(plate)
        plate.fill(self)
        plate.add(picture)
        picture.contentTintColor = .white
        size(72, 72)
        activate(picture.centerXAnchor.constraint(equalTo: centerXAnchor), picture.centerYAnchor.constraint(equalTo: centerYAnchor))
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ name: String) {
        guard Settings.shared.bool("Look.ActionSymbols") else { return }
        turn += 1
        let turn = turn
        picture.image = symbol(name, 28, .semibold)
        alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.turn == turn else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.isOn ? 0.3 : 0
                self.animator().alphaValue = 0
            }
        }
    }
}
