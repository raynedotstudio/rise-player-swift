import AppKit

/// Where a cover stands: the middle of its foot, its size, and how far it is turned away and back from the listener, as in Cover Flow.
struct Stand {
    var foot: CGPoint
    var size: CGSize
    var corners: CGFloat
    var turn: CGFloat = 0
    var depth: CGFloat = 0
    /// How far the eye is from it. Nothing for one that faces the listener.
    var eye: CGFloat = 0

    /// Of a cover that lies flat in `frame`, whose foot is at the least of y.
    init(_ frame: NSRect, corners: CGFloat) {
        foot = CGPoint(x: frame.midX, y: frame.minY)
        size = frame.size
        self.corners = corners
    }

    /// A part of the way from here to there.
    func towards(_ end: Stand, _ way: CGFloat) -> Stand {
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * way }
        var made = self
        made.foot = CGPoint(x: between(foot.x, end.foot.x), y: between(foot.y, end.foot.y))
        made.size = CGSize(width: max(between(size.width, end.size.width), 1), height: max(between(size.height, end.size.height), 1))
        made.corners = max(between(corners, end.corners), 0)
        made.turn = between(turn, end.turn)
        made.depth = between(depth, end.depth)
        made.eye = max(eye, end.eye)
        return made
    }

    /// For a layer as large as `whole` that is held by the middle of its foot.
    func transform(_ whole: CGSize) -> CATransform3D {
        var made = CATransform3DIdentity
        if eye > 0 { made.m34 = -1 / eye }
        made = CATransform3DRotate(CATransform3DTranslate(made, 0, 0, depth), -turn, 0, 1, 0)
        return CATransform3DScale(made, size.width / max(whole.width, 1), size.height / max(whole.height, 1), 1)
    }

    func moved(_ foot: CGPoint) -> Stand {
        var made = self
        made.foot = foot
        return made
    }
}

/// From one place to another on a spring, a little later than the others.
struct Flight {
    static let seconds = 0.58
    /// How much later the next one sets out, and the last.
    static func delay(_ place: Int) -> Double { min(Double(place) * 0.007, 0.09) }

    var from: Stand
    var to: Stand
    var began: Double
    var delay: Double

    /// How far along a spring is that swings past its end by hardly more than can be seen.
    static func way(_ seconds: Double) -> Double {
        guard seconds > 0 else { return 0 }
        guard seconds < Self.seconds else { return 1 }
        let pull = 12.5, give = 0.84, swing = pull * (1 - give * give).squareRoot()
        return 1 - exp(-give * pull * seconds) * (cos(swing * seconds) + give * pull / swing * sin(swing * seconds))
    }

    var now: Stand { from.towards(to, Self.way(CACurrentMediaTime() - began - delay)) }
    var isOver: Bool { CACurrentMediaTime() - began - delay >= Self.seconds }
}

/// Covers that fly over a page from where they were to where they are, when it is shown another way. The page is laid out once, and
/// only layers move. Another change on the way goes on from what is on the screen.
@MainActor
final class CoverFlights {
    /// A cover that is on the screen, in the window's coordinates.
    struct Seen {
        var key: String
        var stand: Stand
        var image: NSImage?
    }

    private var air: [String: Flight] = [:]
    private var sky: Sky?
    private var offset: CGFloat = 0
    /// Those whose own cover waits for it to land.
    private let waiting = NSHashTable<CoverView>.weakObjects()
    var isFlying: Bool { sky != nil }

    /// Where the cover of a card or a row is now, which is on its way while it flies.
    func seen(_ cover: CoverView, _ key: String) -> Seen? {
        guard !cover.isHiddenOrHasHiddenAncestor, cover.window != nil, cover.bounds.width > 4 else { return nil }
        return Seen(key: key, stand: air[key].flatMap { $0.isOver ? nil : $0.now } ?? Self.rest(cover), image: cover.image)
    }

    private static func rest(_ cover: CoverView) -> Stand { Stand(cover.convert(cover.bounds, to: nil), corners: cover.layer?.cornerRadius ?? 0) }

    /// `old` is what was seen, the nearest last. What has no place among `new` fades where it is.
    func fly(_ old: [Seen], to new: [(key: String, cover: CoverView)], over view: NSView, in page: NSView, offset: CGFloat) {
        clear()
        guard Motion.isOn, page.window != nil else { return }
        let sky = Sky(frame: view.frame), began = CACurrentMediaTime()
        page.addSubview(sky, positioned: .above, relativeTo: view)
        self.sky = sky
        self.offset = offset
        var places: [String: (place: Int, cover: CoverView)] = [:]
        for (place, one) in new.enumerated() where places[one.key] == nil { places[one.key] = (place, one.cover) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for one in old {
            guard let (place, cover) = places[one.key], cover.window != nil, cover.bounds.width > 4, air[one.key] == nil else {
                sky.fade(one)
                continue
            }
            // What is the same picture need not be read again before it is seen.
            if cover.image == nil { cover.image = one.image }
            let flight = Flight(from: one.stand, to: Self.rest(cover), began: began, delay: Flight.delay(place))
            air[one.key] = flight
            sky.carry(one, cover.image, flight)
            hide(cover, flight.delay + Flight.seconds)
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + Flight.seconds + 0.13) { [weak self, weak sky] in if let sky, self?.sky === sky { self?.clear() } }
    }

    func clear() {
        sky?.removeFromSuperview()
        sky = nil
        air = [:]
        waiting.allObjects.forEach { $0.layer?.removeAnimation(forKey: Self.away) }
        waiting.removeAllObjects()
    }

    /// The page is scrolled under them.
    func scrolled(_ now: CGFloat) { sky?.scroll(to: now - offset) }

    private static let away = "away"

    private func hide(_ cover: CoverView, _ seconds: Double) {
        let hidden = CABasicAnimation(keyPath: "opacity")
        hidden.fromValue = 0
        hidden.toValue = 0
        hidden.duration = seconds
        cover.layer?.add(hidden, forKey: Self.away)
        waiting.add(cover)
    }

    /// It is used for something else, which does not fly.
    static func rest(_ view: NSView) { [away, appears].forEach { view.layer?.removeAnimation(forKey: $0) } }

    private static let appears = "appears"

    /// Fades in what is there already, once the covers are on their way.
    static func appear(_ view: NSView, after delay: Double = 0.1, seconds: Double = 0.26) {
        guard Motion.isOn, view.window != nil else { return }
        // One that was only just made has none before it is drawn.
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = seconds
        fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: appears)
    }

    /// Lies over the page for as long as they fly.
    private final class Sky: NSView {
        private let covers = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            autoresizingMask = [.width, .height]
            layer?.addSublayer(covers)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func scroll(to along: CGFloat) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            covers.position = CGPoint(x: 0, y: along)
            CATransaction.commit()
        }

        private func place(_ stand: Stand) -> Stand { stand.moved(convert(stand.foot, from: nil)) }

        private func add(_ image: NSImage?, _ size: CGSize) -> CALayer {
            let made = CALayer()
            made.anchorPoint = CGPoint(x: 0.5, y: 0)
            made.bounds = CGRect(origin: .zero, size: size)
            made.masksToBounds = true
            made.cornerCurve = .continuous
            made.contentsGravity = .resizeAspectFill
            made.minificationFilter = .trilinear
            made.contents = image?.drawn
            if image == nil { effectiveAppearance.performAsCurrentDrawingAppearance { made.backgroundColor = NSColor.quaternarySystemFill.cgColor } }
            covers.addSublayer(made)
            return made
        }

        func fade(_ one: Seen) {
            let stand = place(one.stand), made = add(one.image, stand.size)
            made.cornerRadius = stand.corners
            made.position = stand.foot
            made.transform = stand.transform(stand.size)
            made.opacity = 0
            let out = CABasicAnimation(keyPath: "opacity")
            out.fromValue = 1
            out.duration = 0.2
            made.add(out, forKey: nil)
        }

        /// All the places on its way are known, so the screen has nothing to ask for while it flies.
        func carry(_ one: Seen, _ image: NSImage?, _ flight: Flight) {
            let from = place(flight.from), to = place(flight.to), made = add(image, to.size), steps = 42
            made.cornerRadius = to.corners
            made.position = to.foot
            let way = (0...steps).map { from.towards(to, Flight.way(Flight.seconds * Double($0) / Double(steps))) }
            let all = CAAnimationGroup()
            all.animations = [
                keys("position", way.map { NSValue(point: $0.foot) }),
                keys("transform", way.map { NSValue(caTransform3D: $0.transform(to.size)) }),
                keys("cornerRadius", way.map { $0.corners * to.size.height / $0.size.height }),
            ]
            all.duration = Flight.seconds
            all.beginTime = made.convertTime(CACurrentMediaTime(), from: nil) + flight.delay
            all.fillMode = .backwards
            made.add(all, forKey: nil)
        }

        private func keys(_ path: String, _ values: [Any]) -> CAKeyframeAnimation {
            let made = CAKeyframeAnimation(keyPath: path)
            made.values = values
            made.duration = Flight.seconds
            return made
        }
    }
}
