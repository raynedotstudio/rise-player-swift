import AppKit

/// Covers standing in a row, the one in the middle facing the listener and the rest turned towards it. However
/// large the library, there are only as many layers as can be seen. The eye is level with the floor they stand
/// on, so turned covers stand on one line too, and the floor mirrors them.
final class CoverFlow: NSView, NSDraggingSource {
    // The measures are shares of a cover's height or width.
    private static let turned = 62 * CGFloat.pi / 180
    private static let eyeDistance: CGFloat = 3.2
    private static let behind: CGFloat = 0.44
    private static let firstGap: CGFloat = 0.74
    private static let nextGap: CGFloat = 0.25
    private static let mirrorShare: CGFloat = 0.24
    // The frequency of a spring that never swings past its end.
    private static let pull = 15.0
    private static let pullOfFinger = 45.0
    private static let dragShare: CGFloat = 0.4

    private final class Slot {
        let root = CALayer()
        let picture = CALayer()
        let mark = CALayer()
        /// Under the mirror, as those of the covers behind would show through it.
        let ground = CALayer()
        let clip = CALayer()
        let mirror = CALayer()
        let fade = CAGradientLayer()
        var index = -1
        var key = ""
        var task: Task<Void, Never>?

        init() {
            root.anchorPoint = CGPoint(x: 0.5, y: 0)
            picture.masksToBounds = true
            picture.contentsGravity = .resizeAspectFill
            picture.minificationFilter = .trilinear
            mark.contentsGravity = .resizeAspect
            clip.masksToBounds = true
            mirror.contentsGravity = .resizeAspectFill
            mirror.masksToBounds = true
            mirror.transform = CATransform3DMakeScale(1, -1, 1)
            fade.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.withAlphaComponent(0.1).cgColor, NSColor.black.withAlphaComponent(0.32).cgColor]
            fade.locations = [0, 0.5, 1]
            clip.mask = fade
            clip.addSublayer(mirror)
            picture.addSublayer(mark)
            root.addSublayer(ground)
            root.addSublayer(clip)
            root.addSublayer(picture)
        }

        func fit(_ size: CGSize, corners: CGFloat) {
            root.bounds = CGRect(origin: .zero, size: size)
            picture.frame = root.bounds
            picture.cornerRadius = corners
            picture.cornerCurve = .continuous
            let side = min(size.width, size.height) * 0.36
            mark.frame = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            let low = (size.height * CoverFlow.mirrorShare).rounded()
            clip.frame = CGRect(x: 0, y: -low - 1, width: size.width, height: low)
            ground.frame = clip.frame
            fade.frame = clip.bounds
            mirror.bounds = CGRect(origin: .zero, size: size)
            mirror.position = CGPoint(x: size.width / 2, y: low - size.height / 2)
            mirror.cornerRadius = corners
        }
    }

    private(set) var items: [GridItem] = []
    private var aspect: CGFloat = 1
    private var isRound = false
    private var most: CGFloat = 380
    private var shown: [Int: Slot] = [:]
    private var spare: [Slot] = []
    // Where the covers are, where they are going and how fast, all in covers from the first.
    private var at = 0.0
    private var wanted = 0.0
    private var speed = 0.0
    private var link: CADisplayLink?
    /// For while the window is not on a screen, as in `Way`.
    private var other: Timer?
    private var last = 0.0
    private(set) var current = -1
    private var cover = CGSize(width: 200, height: 200)
    private var floor: CGFloat = 0
    private var aside = 6
    private var pressed: (at: NSPoint, from: Double)?
    private var isDragging = false
    private var rest: Timer?
    private var isOver = false { didSet { showPlay() } }
    private let play = IconButton("play.fill", "Play", side: 40, points: 16) {}
    private let glass = GlassView()

    var middleChanged: () -> Void = {}
    var isMoving: Bool { link != nil || isDragging }
    /// Where its mirror ends, for what is said below it.
    var bottom: CGFloat { floor - cover.height * Self.mirrorShare }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        // The cover that faces the listener is the one the keys are about.
        focusRingType = .none
        glass.cornerRadius = 20
        glass.show(play)
        glass.isHidden = true
        play.target = self
        play.action = #selector(playPressed)
        addSubview(glass)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Cover Flow")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var middleFrame: NSRect { NSRect(x: bounds.midX - cover.width / 2, y: floor, width: cover.width, height: cover.height) }
    private var chosen: Int { items.isEmpty ? -1 : min(max(Int(wanted.rounded()), 0), items.count - 1) }
    var item: GridItem? { items.indices.contains(chosen) ? items[chosen] : nil }

    /// Shows other items, and stays with the one that was in the middle if it is still there.
    func show(_ new: [GridItem], aspect: CGFloat, round: Bool, size: CardSize) {
        let key = item.map(Self.key)
        let place = key.flatMap { key in new.firstIndex { Self.key($0) == key } } ?? min(max(chosen, 0), max(new.count - 1, 0))
        shown.keys.forEach(letGo)
        items = new
        self.aspect = aspect
        isRound = round
        most = size == .small ? 260 : size == .large ? 560 : 380
        at = Double(place)
        wanted = at
        speed = 0
        current = -1
        layoutCovers()
    }

    private static func key(_ item: GridItem) -> String { item.title + "\n" + (item.files.first ?? item.art ?? item.subtitle) }

    override func layout() {
        super.layout()
        layoutCovers()
    }

    private func layoutCovers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let above: CGFloat = 12
        let room = (bounds.height - above) / (1 + Self.mirrorShare)
        let height = max(72, min(most / sqrt(aspect), room, bounds.width * 0.6 / aspect)).rounded()
        cover = CGSize(width: (height * aspect).rounded(), height: height)
        floor = (bounds.height - above - height - max(0, (bounds.height - above - height * (1 + Self.mirrorShare)) * 0.4)).rounded()
        aside = Int(ceil(max(0, bounds.width / 2 + cover.width * Self.nextGap - cover.width * Self.firstGap) / (cover.width * Self.nextGap))) + 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in Array(shown.values) + spare { slot.fit(cover, corners: corners) }
        CATransaction.commit()
        let inset: CGFloat = isRound ? (cover.width * 0.146).rounded() : 12
        glass.frame = NSRect(x: middleFrame.maxX - 40 - inset, y: floor + inset, width: 40, height: 40)
        draw()
    }

    private var corners: CGFloat { isRound ? cover.width / 2 : Theme.coverCorners(cover.width) }

    // MARK: Moving

    /// Goes there, which can be between two covers while a finger is on them.
    private func go(_ place: Double) {
        guard !items.isEmpty else { return }
        wanted = min(max(place, 0), Double(items.count - 1))
        // Passing hundreds of covers would show none of them.
        let far = Double(aside + 2)
        if abs(wanted - at) > far { at = wanted - (wanted > at ? far : -far) }
        guard Motion.isOn, window != nil else {
            at = wanted
            speed = 0
            return draw()
        }
        guard link == nil else { return }
        last = CACurrentMediaTime()
        link = displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, CACurrentMediaTime() - self.last > 0.045 { self.frame() } }
        }
        RunLoop.main.add(timer, forMode: .common)
        other = timer
    }

    func go(to index: Int) { go(Double(index)) }

    private func stop() {
        link?.invalidate()
        other?.invalidate()
        (link, other) = (nil, nil)
    }

    @objc private func step() { frame() }

    private func frame() {
        // After a frame that took long, it goes on from where it was rather than leaping ahead.
        let now = CACurrentMediaTime()
        let seconds = min(now - last, 0.05)
        last = now
        let pull = isDragging ? Self.pullOfFinger : Self.pull
        let off = at - wanted, left = exp(-pull * seconds)
        let turn = (speed + pull * off) * seconds
        at = wanted + (off + turn) * left
        speed = (speed - pull * turn) * left
        if abs(at - wanted) < 0.001, abs(speed) < 0.02 {
            at = wanted
            speed = 0
            if !isDragging { stop() }
        }
        draw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
            rest?.invalidate()
            at = wanted.rounded()
            wanted = at
        }
    }

    // MARK: Drawing

    private func place(_ off: Double) -> (middle: CGFloat, angle: CGFloat, depth: CGFloat) {
        let near = CGFloat(min(abs(off), 1)), side: CGFloat = off < 0 ? -1 : 1
        let middle = bounds.midX + side * cover.width * (near * Self.firstGap + CGFloat(max(0, abs(off) - 1)) * Self.nextGap)
        return (middle, side * near * Self.turned, -near * cover.width * Self.behind)
    }

    private func draw() {
        guard cover.width > 0, !items.isEmpty else { return }
        let nearest = min(max(Int(at.rounded()), 0), items.count - 1)
        let wantedRange = max(0, nearest - aside)...min(items.count - 1, nearest + aside)
        shown.keys.filter { !wantedRange.contains($0) }.forEach(letGo)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in wantedRange {
            let slot = shown[index] ?? take(index)
            let place = place(Double(index) - at)
            var perspective = CATransform3DIdentity
            perspective.m34 = -1 / (cover.width * Self.eyeDistance)
            // The outer edge of a cover is the one nearer to the listener.
            let turn = CATransform3DRotate(CATransform3DTranslate(perspective, 0, 0, place.depth), -place.angle, 0, 1, 0)
            slot.root.position = CGPoint(x: place.middle, y: floor)
            slot.root.transform = turn
            slot.root.zPosition = -CGFloat(abs(index - nearest))
            // The outermost come and go here, rather than all at once.
            let edge = min(place.middle, bounds.width - place.middle) / (cover.width * Self.nextGap * 2)
            slot.root.opacity = Float(min(max(edge + 0.5, 0), 1))
        }
        CATransaction.commit()
        glass.layer?.zPosition = 10
        if nearest != current {
            current = nearest
            setAccessibilityValue("\(items[nearest].title), \(nearest + 1) of \(items.count)")
            middleChanged()
        }
        showPlay()
    }

    private func take(_ index: Int) -> Slot {
        let slot = spare.popLast() ?? {
            let made = Slot()
            made.fit(cover, corners: corners)
            layer?.addSublayer(made.root)
            return made
        }()
        slot.index = index
        slot.root.isHidden = false
        shown[index] = slot
        load(slot, items[index])
        return slot
    }

    private func letGo(_ index: Int) {
        guard let slot = shown.removeValue(forKey: index) else { return }
        slot.task?.cancel()
        slot.task = nil
        slot.index = -1
        slot.picture.contents = nil
        slot.mirror.contents = nil
        slot.root.isHidden = true
        spare.append(slot)
    }

    private func load(_ slot: Slot, _ item: GridItem) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Opaque, as the covers behind it would show through.
            let plain = NSColor.windowBackgroundColor.blended(withFraction: 0.12, of: .labelColor) ?? .gray
            slot.picture.backgroundColor = plain.cgColor
            slot.mirror.backgroundColor = plain.cgColor
            slot.ground.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        let index = slot.index
        if let ready = Artwork.shared.ready(item) { return put(ready, on: slot) }
        put(nil, on: slot)
        slot.mark.contents = Self.mark(item.symbol)
        slot.task = Task { [weak self, weak slot] in
            // One that is only passed is not read.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let picture = await Artwork.shared.picture(for: item)
            guard !Task.isCancelled, let self, let slot, slot.index == index, let picture else { return }
            put(picture, on: slot)
        }
    }

    private func put(_ picture: NSImage?, on slot: Slot) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        slot.picture.contents = picture
        slot.mirror.contents = picture
        slot.mark.isHidden = picture != nil
        CATransaction.commit()
    }

    private static var marks: [String: NSImage] = [:]

    private static func mark(_ name: String) -> NSImage {
        if let known = marks[name] { return known }
        let picture = symbol(name, 80, .light).withSymbolConfiguration(.init(paletteColors: [.gray])) ?? NSImage()
        marks[name] = picture
        return picture
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        for (index, slot) in shown where items.indices.contains(index) { load(slot, items[index]) }
    }

    private func showPlay() {
        let show = isOver && link == nil && !isDragging && item?.play != nil
        Motion.show(glass, show)
    }

    // MARK: Using it

    private func index(at point: NSPoint) -> Int? {
        guard current >= 0 else { return nil }
        let eye = cover.width * Self.eyeDistance
        func covers(_ index: Int) -> Bool {
            guard shown[index] != nil, point.y >= floor else { return false }
            let place = place(Double(index) - at)
            func edge(_ along: CGFloat) -> (x: CGFloat, scale: CGFloat) {
                let scale = eye / (eye - place.depth - along * sin(place.angle))
                return (place.middle + along * cos(place.angle) * scale, scale)
            }
            let left = edge(-cover.width / 2), right = edge(cover.width / 2)
            guard point.x >= left.x, point.x <= right.x else { return false }
            let along = (point.x - left.x) / max(1, right.x - left.x)
            let tall = cover.height * (left.scale + (right.scale - left.scale) * along)
            guard isRound else { return point.y <= floor + tall }
            let across = along * 2 - 1, up = (point.y - floor) / tall * 2 - 1
            return across * across + up * up <= 1
        }
        for away in 0...aside {
            if covers(current + away) { return current + away }
            if covers(current - away) { return current - away }
        }
        return nil
    }

    private func point(_ event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressed = (point(event), at)
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let now = point(event)
        if !isDragging {
            // The cover in the middle can be taken away, by dragging it up or down.
            if abs(now.y - pressed.at.y) > 8, index(at: pressed.at) == chosen, let item, !item.files.isEmpty { return takeAway(item, event) }
            guard abs(now.x - pressed.at.x) >= 6 else { return }
            self.pressed = (now, at)
            isDragging = true
            return
        }
        go(pressed.from - Double((now.x - pressed.at.x) / (cover.width * Self.dragShare)))
    }

    private func takeAway(_ item: GridItem, _ event: NSEvent) {
        pressed = nil
        let frame = NSRect(x: point(event).x - 40, y: point(event).y - 40, width: 80, height: 80)
        let dragged = item.files.filter { !$0.contains("://") }.map { path -> NSDraggingItem in
            let one = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: path) as NSURL)
            one.setDraggingFrame(frame, contents: Artwork.shared.ready(item))
            return one
        }
        if !dragged.isEmpty { beginDraggingSession(with: dragged, event: event, source: self) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        if isDragging {
            isDragging = false
            // It goes on for a little, as it was thrown.
            return go((wanted + speed * 0.18).rounded())
        }
        guard pressed != nil, let index = index(at: point(event)) else { return }
        if index == chosen { items[index].open() } else { go(to: index) }
    }

    override func mouseMoved(with event: NSEvent) { isOver = index(at: point(event)) == current }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { isOver = false }

    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            if delta != 0 { go(wanted - Double(delta / (cover.width * Self.dragShare))) }
        } else if delta != 0 {
            go(wanted.rounded() - (delta > 0 ? 1 : -1))
        }
        rest?.invalidate()
        if event.phase == .ended && event.momentumPhase == [] || event.momentumPhase == .ended {
            rest = .scheduledTimer(withTimeInterval: 0.05, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.settle() } }
        } else {
            rest = .scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.settle() } }
        }
    }

    private func settle() { go(wanted.rounded()) }

    override func keyDown(with event: NSEvent) {
        let now = wanted.rounded()
        switch event.keyCode {
        case 123, 126: go(now - 1)
        case 124, 125: go(now + 1)
        case 115: go(0)
        case 119: go(Double(items.count - 1))
        case 116: go(now - 10)
        case 121: go(now + 10)
        case 36, 76: item?.open()
        default:
            // A letter goes to the first name that begins with it, after the one in the middle.
            guard let typed = event.charactersIgnoringModifiers, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  typed.rangeOfCharacter(from: .alphanumerics) != nil else { return super.keyDown(with: event) }
            let after = Array(items.indices.dropFirst(chosen + 1)) + Array(items.indices.prefix(chosen + 1))
            if let found = after.first(where: { items[$0].title.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }) { go(to: found) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = index(at: point(event)) else { return nil }
        go(to: index)
        return items[index].menu?()
    }

    override func accessibilityPerformPress() -> Bool { item?.open(); return true }
    override func accessibilityPerformIncrement() -> Bool { go(wanted.rounded() + 1); return true }
    override func accessibilityPerformDecrement() -> Bool { go(wanted.rounded() - 1); return true }
    @objc private func playPressed() { item?.play?() }
}

/// Cover Flow as a page shows it: the covers, what the one in the middle is, a bar to go far with, and below
/// them its page, if the listener wants that and there is room.
final class FlowView: NSView {
    let covers = CoverFlow()
    private let group = label("", 13, .semibold, .secondaryLabelColor)
    private let title = label("", 17, .semibold)
    private let subtitle = label("", 13, .regular, .secondaryLabelColor)
    private let detail = label("", 12, .regular, .secondaryLabelColor)
    private let bar = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let line = FillView(.separatorColor)
    private weak var owner: PageViewController?
    private var firsts: [(first: Int, title: String)] = []
    private var wantsPage = false
    private var below: PageViewController?
    private var belowIs: Page?
    private var stay: Timer?
    /// Its page is not that of the cover in the middle, and is on its way out.
    private var isPassing = false
    private var share: CGFloat = 0.5

    var bottomInset: CGFloat = 0 { didSet { if bottomInset != oldValue { needsLayout = true } } }

    init(owner: PageViewController) {
        self.owner = owner
        super.init(frame: .zero)
        bar.controlSize = .small
        bar.target = self
        bar.action = #selector(slid)
        bar.setAccessibilityLabel("Place in Cover Flow")
        for words in [group, title, subtitle, detail] { words.alignment = .center }
        for view in [covers, group, title, subtitle, detail, bar, line] as [NSView] { addSubview(view) }
        covers.middleChanged = { [weak self] in self?.middleChanged() }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// The keys that go along the covers do so wherever the focus is, unless something else has a use for them: words that are
    /// written, a control, or the page below.
    func take(_ event: NSEvent) -> Bool {
        guard [123, 124, 125, 126, 115, 119, 116, 121].contains(event.keyCode), event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              window != nil, !isHiddenOrHasHiddenAncestor, covers.items.count > 1 else { return false }
        if let focus = window?.firstResponder as? NSView, focus !== covers {
            if focus is NSText || focus is NSControl || focus is NSCollectionView || focus is SeekBar { return false }
            if let below, focus.isDescendant(of: below.view) { return false }
        }
        covers.keyDown(with: event)
        return true
    }

    /// What it looks like now, for that to fade away.
    func still() -> NSView? {
        guard Motion.isOn, window != nil, bounds.width > 0, let picture = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: picture)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(picture)
        let made = NSImageView(image: image)
        made.frame = frame
        return made
    }

    func takeFocus() {
        guard let window, !(window.firstResponder is NSText) else { return }
        window.makeFirstResponder(covers)
    }

    func leave() {
        stay?.invalidate()
        dropPage()
        removeFromSuperview()
    }

    func show(_ sections: [GridSection], _ arrangement: Arrangement) {
        let items = sections.flatMap(\.items)
        firsts = []
        var first = 0
        for section in sections {
            if let title = section.title { firsts.append((first, title)) }
            first += section.items.count
        }
        group.isHidden = firsts.isEmpty
        title.isHidden = sections.first?.showsTitle == false
        wantsPage = arrangement.showsFlowPage
        share = [.small: 0.42, .large: 0.6][arrangement.size] ?? 0.5
        bar.maxValue = Double(max(items.count - 1, 1))
        bar.isHidden = items.count < 2
        let style = sections.first?.style ?? .card
        covers.show(items, aspect: style == .wide ? 16 / 9 : 1, round: style == .round && Settings.shared.string("Look.ArtistShape") == "Round", size: arrangement.size)
        needsLayout = true
    }

    func go(toGroup index: Int) { if firsts.indices.contains(index) { covers.go(to: firsts[index].first) } }

    @objc private func slid() { covers.go(to: Int(bar.doubleValue.rounded())) }

    private func middleChanged() {
        guard covers.items.indices.contains(covers.current) else { return }
        let item = covers.items[covers.current]
        title.stringValue = item.title
        subtitle.stringValue = item.subtitle
        detail.stringValue = item.detail
        group.stringValue = firsts.last { $0.first <= covers.current }?.title ?? ""
        if NSEvent.pressedMouseButtons == 0 || bar.currentEditor() == nil { bar.doubleValue = Double(covers.current) }
        // Covers that are only passed do not have their pages made.
        stay?.invalidate()
        guard wantsPage else { return }
        // The one there is goes once another cover is in the middle, and comes back when that is passed only.
        pass(item.page != belowIs)
        stay = .scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                guard !self.covers.isMoving else { return }
                timer.invalidate()
                self.showPage()
            }
        }
    }

    private var hasRoom: Bool { bounds.height - bottomInset >= 420 }

    private static let fades = 0.14

    /// Fades it out, where it can no longer be used, or in again.
    private func pass(_ isIt: Bool) {
        guard let page = below?.view, isPassing != isIt else { return }
        isPassing = isIt
        Motion.run(Self.fades, { page.animator().alphaValue = isIt ? 0 : 1 })
    }

    private func showPage() {
        guard wantsPage, hasRoom, let page = covers.item?.page, let owner else { return dropPage() }
        guard page != belowIs else { return pass(false) }
        // The last one stays under the next until that is drawn.
        let old = below
        let made = ContentViewController.make(page)
        below = made
        belowIs = page
        isPassing = false
        owner.addChild(made)
        made.view.translatesAutoresizingMaskIntoConstraints = true
        made.view.frame = pageFrame
        addSubview(made.view)
        made.bottomInset = bottomInset
        made.view.layoutSubtreeIfNeeded()
        made.reload()
        old?.removeFromParent()
        guard Motion.isOn else { return old?.view.removeFromSuperview() ?? () }
        Motion.slideIn(made.view, by: CGVector(dx: 0, dy: 10), seconds: 0.2)
        guard let old else { return }
        Motion.run(Self.fades, { old.view.animator().alphaValue = 0 }, then: { old.view.removeFromSuperview() })
    }

    private func dropPage() {
        below?.view.removeFromSuperview()
        below?.removeFromParent()
        below = nil
        belowIs = nil
        isPassing = false
    }

    private var pageFrame = NSRect.zero

    override func layout() {
        super.layout()
        let room = bounds.height - bottomInset
        let split = wantsPage && hasRoom
        let top = split ? min(room * share, room - 190).rounded() : room
        pageFrame = NSRect(x: 0, y: top + 1, width: bounds.width, height: max(bounds.height - top - 1, 0))
        if !split { dropPage() } else if below == nil, !covers.isMoving, !covers.items.isEmpty { DispatchQueue.main.async { [weak self] in if self?.below == nil { self?.showPage() } } }
        let words: CGFloat = 92
        let above: CGFloat = group.isHidden ? 0 : 24
        group.frame = NSRect(x: 24, y: 2, width: bounds.width - 48, height: 20)
        covers.frame = NSRect(x: 0, y: above, width: bounds.width, height: max(top - words - above, 80))
        var y = covers.frame.minY + covers.frame.height - covers.bottom + 10
        y = min(y, top - words + 4)
        for line in [title, subtitle, detail] where !line.isHidden {
            line.frame = NSRect(x: 24, y: y, width: bounds.width - 48, height: line === title ? 23 : 18)
            y += line === title ? 23 : 17
        }
        let width = min(bounds.width - 48, 420)
        bar.frame = NSRect(x: (bounds.width - width) / 2, y: min(y + 4, top - 22), width: width, height: 18)
        line.isHidden = !split
        line.frame = NSRect(x: 0, y: top, width: bounds.width, height: 1)
        if let page = below?.view, page.frame != pageFrame { page.frame = pageFrame }
    }
}
