import AppKit
import Combine

/// Light in the colour of the cover that spills out from behind it, steadily or with the beat.
final class Glow: NSView {
    private var beat: OpaquePointer?
    private var timer: Timer?
    private var last = 0.0
    private var follow: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowOffset = .zero
        layer?.shadowOpacity = 0
        let player = Player.shared
        player.$isPlaying.removeDuplicates().map { _ in () }.merge(with: player.$accent.map { _ in () }).receive(on: RunLoop.main).sink { [weak self] in self?.update() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if ["Look.Glow", "Look.Animations", "Player.AccentColour"].contains(note.object as? String) { self?.update() }
        }.store(in: &follow)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification).sink { [weak self] note in
            guard let self, let of = note.object as? NSWindow, of === window else { return }
            isCovered = !of.occlusionState.contains(.visible)
        }.store(in: &follow)
    }

    /// Nobody sees it while other windows cover this one, or it is in the Dock.
    private var isCovered = false { didSet { if isCovered != oldValue { update() } } }

    required init?(coder: NSCoder) { fatalError() }
    deinit { rise_beat_close(beat) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); update() }
    override func viewDidHide() { super.viewDidHide(); update() }
    override func viewDidUnhide() { super.viewDidUnhide(); update() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let corners = Theme.coverCorners(bounds.width)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: min(corners, bounds.width / 2), cornerHeight: min(corners, bounds.height / 2), transform: nil)
        layer?.shadowRadius = max(bounds.width * 0.07, 1)
        CATransaction.commit()
    }

    private func update() {
        layer?.shadowColor = (Player.shared.accent ?? Theme.accent).cgColor
        let kind = Hearing.glow
        let isSeen = window != nil && !isHiddenOrHasHiddenAncestor && !isCovered
        let moves = kind == "Beat" && Player.shared.isPlaying && isSeen && Motion.isOn
        moves ? listen() : rest()
        if !moves { show(kind == "Off" ? 0 : 0.6, over: 0.4) }
    }

    private func listen() {
        guard timer == nil else { return }
        if beat == nil { _ = rise_beat_open(&beat) }
        guard let beat else { return }
        _ = rise_beat_listen(beat, true)
        last = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval: 0.033, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let beat = self.beat else { return }
                let now = CACurrentMediaTime()
                let strength = rise_beat_next(beat, min((now - self.last) * 1000, 100))
                self.last = now
                self.show(0.4 + 0.6 * Float(strength), over: 0)
            }
        }
    }

    private func rest() {
        timer?.invalidate()
        timer = nil
        if let beat { _ = rise_beat_listen(beat, false) }
    }

    private func show(_ level: Float, over seconds: Double) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.isOn ? seconds : 0)
        layer?.shadowOpacity = level
        layer?.shadowRadius = max(bounds.width * 0.07, 1) * CGFloat(0.6 + 0.6 * level)
        CATransaction.commit()
    }
}
