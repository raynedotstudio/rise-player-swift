import AppKit

/// Whether things move: the listener's setting, unless the Mac is asked to reduce motion.
@MainActor
enum Motion {
    static var isOn: Bool { Settings.shared.bool("Look.Animations") && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Fast at first, and long in coming to rest.
    static let settling = CAMediaTimingFunction(controlPoints: 0.165, 0.84, 0.44, 1)
    nonisolated static let settles = 0.34

    /// Animates what `changes` does through animators, or does it at once.
    static func run(_ seconds: Double, _ changes: () -> Void, then: (@MainActor () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = isOn ? seconds : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            changes()
        }, completionHandler: { MainActor.assumeIsolated { then?() } })
    }

    // MARK: Things that already are where they belong

    /// How far along something is that goes from one end to the other, for a part of the way.
    static func part(_ way: Double, _ from: Double, _ to: Double) -> Double { min(max((way - from) / (to - from), 0), 1) }

    /// Draws a view where it was, in the window's coordinates, and lets it settle where it is now. Layout is done by then,
    /// so only the layer moves. Another one on top of it goes on from what is on the screen.
    static func glide(_ view: NSView, from old: NSRect, scaled: Bool = false, seconds: Double = settles) {
        guard isOn, view.window != nil, let layer = view.layer, let above = view.superview, old.width > 0, old.height > 0, view.bounds.height > 0 else { return }
        let was = above.convert(old, from: nil), now = view.frame, anchor = layer.anchorPoint
        let scale = scaled ? was.height / now.height : 1
        // Of the point it is held by, which is a corner or the middle.
        let across = was.minX + anchor.x * now.width * scale - (now.minX + anchor.x * now.width)
        let up = was.minY + anchor.y * now.height * scale - (now.minY + anchor.y * now.height)
        guard abs(across) > 0.5 || abs(up) > 0.5 || abs(scale - 1) > 0.01 else { return }
        move(layer, from: CATransform3DScale(CATransform3DMakeTranslation(across, up, 0), scale, scale, 1), seconds)
    }

    private static func move(_ layer: CALayer, from start: CATransform3D, _ seconds: Double, after delay: Double = 0) {
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = start
        animation.toValue = CATransform3DIdentity
        animation.isAdditive = true
        animation.duration = seconds
        animation.timingFunction = settling
        wait(animation, delay, layer)
        layer.add(animation, forKey: nil)
    }

    /// It is where it starts from until its turn comes.
    private static func wait(_ animation: CAAnimation, _ delay: Double, _ layer: CALayer) {
        guard delay > 0 else { return }
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        animation.fillMode = .backwards
    }

    /// Lets it come in from a little aside, as far as `by` says, in the coordinates of what it is in.
    static func slideIn(_ view: NSView, by: CGVector, fades: Bool = true, seconds: Double = 0.24, after delay: Double = 0) {
        guard isOn, view.window != nil, let layer = view.layer else { return }
        if by != .zero { move(layer, from: CATransform3DMakeTranslation(by.dx, by.dy, 0), seconds, after: delay) }
        if fades { appear(view, seconds: seconds, after: delay) }
    }

    /// Fades in what is there already.
    static func appear(_ view: NSView, seconds: Double = 0.2, after delay: Double = 0) {
        guard isOn, view.window != nil, let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        wait(fade, delay, layer)
        layer.add(fade, forKey: "appear")
    }

    /// Whatever is drawn otherwise from now on fades in over what is drawn.
    static func crossfade(_ view: NSView, seconds: Double = 0.2) {
        guard isOn, view.window != nil, let layer = view.layer else { return }
        let fade = CATransition()
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: kCATransition)
    }

    /// Gives a little under the finger and comes back.
    static func bounce(_ view: NSView, to small: CGFloat = 0.9) {
        guard isOn, view.window != nil, let layer = view.layer else { return }
        // Around its middle, wherever the layer is held.
        let across = (0.5 - layer.anchorPoint.x) * view.bounds.width, up = (0.5 - layer.anchorPoint.y) * view.bounds.height
        let pressed = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(across, up, 0), small, small, 1), -across, -up, 0)
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = [CATransform3DIdentity, pressed, CATransform3DIdentity]
        animation.keyTimes = [0, 0.3, 1]
        animation.isAdditive = true
        animation.duration = 0.26
        animation.timingFunctions = [CAMediaTimingFunction(name: .easeOut), settling]
        layer.add(animation, forKey: "bounce")
    }

    /// Springs up to this size, or back, swinging past it twice, and stays like that.
    static func spring(_ view: NSView, to size: CGFloat, seconds: Double = 0.6) {
        guard let layer = view.layer else { return }
        let key = "spring", was = layer.presentation()?.value(forKeyPath: "transform.scale.x") as? CGFloat ?? 1
        guard isOn, view.window != nil else { return layer.removeAnimation(forKey: key) }
        let across = (0.5 - layer.anchorPoint.x) * view.bounds.width, up = (0.5 - layer.anchorPoint.y) * view.bounds.height
        let steps = 48, swings = 2.0, give = 6.0
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = (0 ... steps).map { step -> CATransform3D in
            let left = 1 - Double(step) / Double(steps)
            let off = (exp(give * left) - 1) / (exp(give) - 1) * sin((2 * .pi * swings + .pi / 2) * left)
            let now = size + (was - size) * CGFloat(off)
            return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(across, up, 0), now, now, 1), -across, -up, 0)
        }
        animation.isAdditive = true
        animation.duration = seconds
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = size == 1
        layer.add(animation, forKey: key)
    }

    /// Shows or hides something, which others can count on at once through `isHidden` when it is shown.
    static func show(_ view: NSView, _ shown: Bool, seconds: Double = 0.15) {
        guard shown != (!view.isHidden && view.alphaValue == 1) else { return }
        guard isOn, view.window != nil else {
            view.isHidden = !shown
            return view.alphaValue = 1
        }
        if shown, view.isHidden {
            view.alphaValue = 0
            view.isHidden = false
        }
        run(seconds, { view.animator().alphaValue = shown ? 1 : 0 }, then: { [weak view] in
            guard let view, !shown, view.alphaValue == 0 else { return }
            view.isHidden = true
            view.alphaValue = 1
        })
    }

    /// Moves what is in the window from where it was before `change`. What was not there yet comes in with a fade.
    static func settle(_ views: () -> [NSView], _ change: () -> Void) {
        guard isOn else { return change() }
        let before = views().filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }.map { ($0, $0.superview?.convert($0.frame, to: nil) ?? .zero) }
        change()
        let known = Dictionary(before.map { (ObjectIdentifier($0.0), $0.1) }) { first, _ in first }
        for view in views() where view.window != nil {
            if let was = known[ObjectIdentifier(view)] { glide(view, from: was) } else { appear(view, seconds: 0.25) }
        }
    }
}

/// A number that goes to where it is wanted like something on a spring that never swings past, and can be turned round on the way.
@MainActor
final class Way: NSObject {
    private(set) var at: Double
    private(set) var end: Double
    private var speed = 0.0
    private var last = 0.0
    private var link: CADisplayLink?
    /// The screen says nothing to a window that is not on it, and what was on its way has to arrive there too.
    private var spare: Timer?
    private let pull: Double
    private let step: (Double) -> Void
    private let done: (Double) -> Void
    var isMoving: Bool { link != nil }
    /// How near it has to be to have arrived.
    var near = 0.002

    init(_ at: Double = 0, pull: Double = 19, step: @escaping (Double) -> Void, done: @escaping (Double) -> Void = { _ in }) {
        (self.at, end, self.pull, self.step, self.done) = (at, at, pull, step, done)
    }

    /// `view` says which screen it is drawn on.
    func go(to end: Double, in view: NSView, animated: Bool = true) {
        self.end = end
        guard animated, Motion.isOn, view.window != nil else { return jump(to: end) }
        guard link == nil else { return }
        guard at != end else { return done(end) }
        last = CACurrentMediaTime()
        link = view.displayLink(target: self, selector: #selector(frame))
        link?.add(to: .main, forMode: .common)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, CACurrentMediaTime() - self.last > 0.045 { self.frame() } }
        }
        RunLoop.main.add(timer, forMode: .common)
        spare = timer
    }

    func jump(to end: Double) {
        stop()
        (at, self.end) = (end, end)
        step(at)
        done(at)
    }

    /// Stays where it is.
    func stop() {
        link?.invalidate()
        spare?.invalidate()
        (link, spare) = (nil, nil)
        speed = 0
        end = at
    }

    /// Something else has put it there.
    func set(_ place: Double) {
        at = place
        if link == nil { end = place }
    }

    @objc private func frame() {
        let now = CACurrentMediaTime()
        advance(min(now - last, 0.05))
        last = now
    }

    /// Goes on by so many seconds.
    func advance(_ seconds: Double) {
        let off = at - end, left = exp(-pull * seconds), turn = (speed + pull * off) * seconds
        at = end + (off + turn) * left
        speed = (speed - pull * turn) * left
        if abs(at - end) < near, abs(speed) < near * 40 { return jump(to: end) }
        step(at)
    }
}

/// Where the cover was that was clicked to open a page, for it to fly to the top of that.
@MainActor
enum CardFlight {
    private static var from: (image: NSImage, frame: NSRect, corners: CGFloat, at: Double)?

    static func leave(_ image: NSImage?, _ frame: NSRect, corners: CGFloat) {
        from = image.map { ($0, frame, corners, CACurrentMediaTime()) }
    }

    /// Lands on `cover`, if the page was opened by that click. The cover is in a list, which only has it a moment later.
    static func land(on cover: NSView, corners: @escaping () -> CGFloat, in view: NSView) {
        guard let start = from else { return }
        from = nil
        land(start, cover, corners, view)
    }

    private static func land(_ start: (image: NSImage, frame: NSRect, corners: CGFloat, at: Double), _ cover: NSView, _ corners: @escaping () -> CGFloat, _ view: NSView) {
        guard CACurrentMediaTime() - start.at < 0.6, view.window != nil else { return }
        view.layoutSubtreeIfNeeded()
        guard cover.window != nil, cover.bounds.width > 4 else {
            return DispatchQueue.main.async { [weak cover, weak view] in if let cover, let view { land(start, cover, corners, view) } }
        }
        // One that is scrolled out of the page has nowhere to land.
        guard view.bounds.intersects(cover.convert(cover.bounds, to: view)) else { return }
        FlyingCover.fly(start.image, in: view, from: view.convert(start.frame, from: nil), to: { [weak cover, weak view] in
            guard let cover, let view, cover.window != nil else { return nil }
            return cover.convert(cover.bounds, to: view)
        }, corners: (start.corners, corners()), hiding: [cover])
    }
}

/// The cover of a song on its way from one place in the window to another.
@MainActor
final class FlyingCover: NSView {
    private let picture = CALayer()

    init(_ image: NSImage?) {
        super.init(frame: .zero)
        wantsLayer = true
        picture.contents = image?.drawn
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerCurve = .continuous
        picture.backgroundColor = NSColor.gray.withAlphaComponent(image == nil ? 0.4 : 0).cgColor
        picture.minificationFilter = .trilinear
        layer?.addSublayer(picture)
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `way` of the way from one to the other, both in the coordinates of what it is in.
    func place(_ from: NSRect, _ to: NSRect, corners: (CGFloat, CGFloat), _ way: Double) {
        let way = CGFloat(way)
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * way }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = NSRect(x: between(from.minX, to.minX), y: between(from.minY, to.minY), width: between(from.width, to.width), height: between(from.height, to.height))
        picture.frame = bounds
        picture.cornerRadius = between(corners.0, corners.1)
        CATransaction.commit()
    }

    /// Flies one over `view`, and hides what is at either end for as long as that takes.
    static func fly(_ image: NSImage?, in view: NSView, from: NSRect, to: @escaping () -> NSRect?, corners: (CGFloat, CGFloat), hiding: [NSView], then: @escaping () -> Void = {}) {
        guard Motion.isOn, view.window != nil, image != nil, from.width > 4, let first = to(), first.width > 4 else { return then() }
        let flyer = FlyingCover(image)
        view.addSubview(flyer)
        hide(hiding)
        flyer.place(from, first, corners: corners, 0)
        flyer.way = Way(pull: 17, step: { [weak flyer] way in
            guard let flyer, let end = to() else { return }
            flyer.place(from, end, corners: corners, way)
        }, done: { [weak flyer] _ in
            // They come back also when the page it flew over has gone meanwhile.
            unhide(hiding)
            flyer?.removeFromSuperview()
            flyer?.way = nil
            then()
        })
        flyer.way?.go(to: 1, in: view)
    }

    private var way: Way?

    /// How many are on their way to or from a cover, and how much of it could be seen before the first of them. One may set out
    /// while another is still in the air, and the cover is back once the last has landed.
    private static var away: [ObjectIdentifier: (count: Int, was: CGFloat)] = [:]

    private static func hide(_ views: [NSView]) {
        for view in views {
            let known = away[ObjectIdentifier(view)]
            away[ObjectIdentifier(view)] = ((known?.count ?? 0) + 1, known?.was ?? view.alphaValue)
            view.alphaValue = 0
        }
    }

    private static func unhide(_ views: [NSView]) {
        for view in views {
            guard let known = away.removeValue(forKey: ObjectIdentifier(view)) else { continue }
            if known.count > 1 { away[ObjectIdentifier(view)] = (known.count - 1, known.was) } else { view.alphaValue = known.was }
        }
    }
}
