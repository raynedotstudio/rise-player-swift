import AppKit
import Combine

/// Where the song is. Drag it, click it, or use the arrow keys once it has the focus.
final class SeekBar: NSView {
    private var fraction = 0.0
    private var drawn = -1.0, drawnOf: Int64 = -1
    private var dragging: Double? { didSet { needsDisplay = true } }
    private var hover: CGFloat? { didSet { needsDisplay = true } }
    private var follow: Set<AnyCancellable> = []
    private let tip = label("", 11, .medium, .white)
    private let bubble = FillView(.black.withAlphaComponent(0.75), corners: 6)
    private let picture = SeekPreview()
    /// Its own colour, where it lies over a picture.
    var tint: NSColor? { didSet { needsDisplay = true } }
    /// Told the time under the pointer while it is dragged.
    var preview: ((Int64) -> Void)?

    init() {
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 20).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Position")
        bubble.isHidden = true
        bubble.addSubview(tip)
        let player = Player.shared
        player.$position.combineLatest(player.$duration).receive(on: RunLoop.main).sink { [weak self] position, duration in
            guard let self else { return }
            fraction = duration > 0 ? min(Double(position) / Double(duration), 1) : 0
            setAccessibilityValue(Format.time(position))
            // A long song moves it by less than can be seen each time.
            let at = (Double(max(bounds.width - 14, 0)) * fraction * 2).rounded()
            if dragging == nil, at != drawn || duration != drawnOf { (drawn, drawnOf) = (at, duration); needsDisplay = true }
        }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.needsDisplay = true }.store(in: &follow)
        player.$chapters.receive(on: RunLoop.main).sink { [weak self] _ in self?.needsDisplay = true }.store(in: &follow)
        Picture.shared.$loop.receive(on: RunLoop.main).sink { [weak self] _ in self?.needsDisplay = true }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Look.SeekBar" { self?.needsDisplay = true }
        }.store(in: &follow)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    private func share(_ event: NSEvent) -> Double {
        let x = convert(event.locationInWindow, from: nil).x
        return min(max((x - 7) / max(bounds.width - 14, 1), 0), 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = hover != nil || dragging != nil || window?.firstResponder === self
        let usual: CGFloat = ["Thin": 2, "Thick": 7][Settings.shared.string("Look.SeekBar")] ?? 4
        let height = active ? usual + 2 : usual
        let track = NSRect(x: 7, y: bounds.midY - height / 2, width: bounds.width - 14, height: height)
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let x = track.minX + track.width * (dragging ?? fraction)
        NSGraphicsContext.saveGraphicsState()
        parts(of: track).addClip()
        NSColor.labelColor.withAlphaComponent(strong ? 0.45 : 0.2).setFill()
        track.fill()
        (tint ?? Theme.accentForWords).setFill()
        NSRect(x: track.minX, y: track.minY, width: max(x - track.minX, 0), height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        drawLoop(track)
        if active {
            NSColor.white.setFill()
            let side = max(14, usual + 8)
            let knob = NSBezierPath(ovalIn: NSRect(x: x - side / 2, y: bounds.midY - side / 2, width: side, height: side))
            NSShadow.with(blur: 3) { knob.fill() }
        }
    }

    /// The track, with a gap where a chapter starts.
    private func parts(of track: NSRect) -> NSBezierPath {
        let duration = Double(Player.shared.duration)
        let starts = duration > 0 ? Player.shared.chapters.map { $0.timeMs / duration }.filter { $0 > 0 && $0 < 1 } : []
        let path = NSBezierPath()
        var from = track.minX
        for (index, at) in (starts + [1]).enumerated() {
            let isLast = index == starts.count
            let to = track.minX + track.width * at - (isLast ? 0 : 1)
            if to > from { path.append(NSBezierPath(roundedRect: NSRect(x: from, y: track.minY, width: to - from, height: track.height), xRadius: min(track.height, to - from) / 2, yRadius: track.height / 2)) }
            from = to + 2
        }
        return path
    }

    /// The part that is played again and again.
    private func drawLoop(_ track: NSRect) {
        guard let loop = Picture.shared.loop, Player.shared.duration > 0 else { return }
        NSColor.systemOrange.setFill()
        for at in [loop.from, loop.to].compactMap({ $0 }) {
            let x = track.minX + track.width * min(at * 1000 / Double(Player.shared.duration), 1)
            NSBezierPath(roundedRect: NSRect(x: x - 1.5, y: track.midY - 7, width: 3, height: 14), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func point(_ event: NSEvent) {
        hover = convert(event.locationInWindow, from: nil).x
        let duration = Player.shared.duration
        guard duration > 0, let host = superview else { return }
        let ms = Int64(share(event) * Double(duration))
        let chapter = Player.shared.chapters.last { $0.timeMs <= Double(ms) }?.title ?? ""
        tip.stringValue = chapter.isEmpty ? Format.time(ms) : "\(chapter) · \(Format.time(ms))"
        tip.sizeToFit()
        if bubble.superview !== host { host.addSubview(bubble) }
        let size = NSSize(width: tip.frame.width + 14, height: 22)
        let x = convert(NSPoint(x: hover!, y: 0), to: host).x - size.width / 2
        let above = convert(NSPoint(x: 0, y: bounds.maxY), to: host).y
        bubble.frame = NSRect(x: min(max(x, 0), max(host.bounds.width - size.width, 0)), y: host.isFlipped ? above - 26 : above + 4, width: size.width, height: size.height)
        tip.setFrameOrigin(NSPoint(x: 7, y: 4))
        bubble.isHidden = false
        picture.show(Double(ms), at: convert(NSPoint(x: hover!, y: 0), to: nil).x, over: bubble)
    }

    private func hideBubble() {
        bubble.isHidden = true
        picture.hide()
    }

    override func viewDidHide() {
        super.viewDidHide()
        hover = nil
        hideBubble()
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        hideBubble()
    }

    override func mouseEntered(with event: NSEvent) { point(event) }
    override func mouseMoved(with event: NSEvent) { point(event) }

    override func mouseExited(with event: NSEvent) {
        hover = nil
        hideBubble()
    }

    override func mouseDown(with event: NSEvent) { mouseDragged(with: event) }

    override func mouseDragged(with event: NSEvent) {
        dragging = share(event)
        point(event)
        preview?(Int64(share(event) * Double(Player.shared.duration)))
        // A video shows where it is dragged to, but not at every point on the way.
        if Player.shared.now?.isVideo == true, event.type == .leftMouseDragged, Date().timeIntervalSince(lastLook) > 0.2 {
            lastLook = Date()
            Player.shared.seek(to: Int64(share(event) * Double(Player.shared.duration)))
        }
    }

    private var lastLook = Date.distantPast
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow: Player.shared.skip(forward: false)
        case .rightArrow: Player.shared.skip(forward: true)
        case .home: Player.shared.seek(to: 0)
        case .end: Player.shared.seek(to: Player.shared.duration)
        default: super.keyDown(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let to = share(event)
        dragging = nil
        fraction = to
        Player.shared.seek(to: Int64(to * Double(Player.shared.duration)))
        // Let go of elsewhere, the pointer is no longer on it.
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { hover = nil; hideBubble() }
    }

    override func accessibilityPerformIncrement() -> Bool { Player.shared.skip(forward: true); return true }
    override func accessibilityPerformDecrement() -> Bool { Player.shared.skip(forward: false); return true }
}

extension NSShadow {
    static func with(blur: CGFloat, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = blur
        shadow.shadowColor = .black.withAlphaComponent(0.35)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The two times beside a seek bar: how far it is, or what is left once that is clicked, and the length.
@MainActor
final class Times {
    let elapsed = WordButton("Switch between elapsed and remaining time") { Settings.shared.set("Player.TimeRemaining", !Settings.shared.bool("Player.TimeRemaining")) }
    let total = label("0:00", 11, .regular, .secondaryLabelColor)
    private var follow: Set<AnyCancellable> = []
    /// There whatever the setting is, where they have a line of their own.
    private let isAlways: Bool

    init(always: Bool = false) {
        isAlways = always
        total.font = Typeface.digits(11, .regular)
        total.setContentCompressionResistancePriority(.required, for: .horizontal)
        total.setContentHuggingPriority(.required, for: .horizontal)
        elapsed.points = 11
        elapsed.tint = .secondaryLabelColor
        let player = Player.shared
        player.$position.combineLatest(player.$duration).receive(on: RunLoop.main).sink { [weak self] in self?.show($0, $1) }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Player.TimeRemaining" { self?.show(player.position, player.duration) }
            if note.object as? String == "Player.TimeOnSeekBar" { self?.arrange() }
        }.store(in: &follow)
        arrange()
    }

    /// The seek bar with the times at its ends, for whoever has them there.
    func line(_ seek: SeekBar, spacing: CGFloat) -> NSStackView {
        seek.setContentHuggingPriority(.init(1), for: .horizontal)
        let made = stack(.horizontal, spacing, [elapsed, seek, total])
        made.setHuggingPriority(.init(1), for: .horizontal)
        return made
    }

    private func arrange() {
        let beside = isAlways || Settings.shared.bool("Player.TimeOnSeekBar")
        elapsed.isHidden = !beside
        total.isHidden = !beside
        show(Player.shared.position, Player.shared.duration)
    }

    private func show(_ position: Int64, _ duration: Int64) {
        guard !elapsed.isHidden else { return }
        elapsed.show(Self.left(position, duration), "Time: ")
        let whole = duration > 0 ? Format.time(duration) : "Live"
        if total.stringValue != whole { total.stringValue = whole }
    }

    /// How far it is, or how long it still goes on, as the listener last chose.
    static func left(_ position: Int64, _ duration: Int64) -> String {
        Settings.shared.bool("Player.TimeRemaining") && duration > 0 ? "-" + Format.time(duration - position) : Format.time(position)
    }
}
