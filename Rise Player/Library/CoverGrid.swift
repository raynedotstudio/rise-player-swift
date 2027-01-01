import AppKit

/// The covers of a playlist's songs behind its page, in squares. Every few seconds one turns over to another cover, or two that are
/// beside each other trade places, while all of it slowly grows and settles back.
final class CoverGrid: NSView {
    static let most = 9
    private static let every = 2.6, gap: CGFloat = 2
    private let floor = CALayer()
    private var tiles: [CALayer] = []
    private var columns = 0
    private var wanted: [String] = []
    private var pictures: [CGImage] = []
    private var timer: Timer?
    private var reading: Task<Void, Never>?
    private var seen: Any?
    /// Told when it is there, or gone.
    var appeared: (Bool) -> Void = { _ in }
    private(set) var isShown = false
    var isInView = true { didSet { if isInView != oldValue { run() } } }
    var isRunning: Bool { timer != nil }
    var shape: (columns: Int, tiles: Int) { (columns, tiles.count) }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0.3
        // Drawn very small and then as large as it is, all of it is soft, also where two covers meet. Words lie on it.
        floor.shouldRasterize = true
        floor.rasterizationScale = 0.06
        floor.minificationFilter = .trilinear
        layer?.addSublayer(floor)
        var depth = CATransform3DIdentity
        depth.m34 = -1 / 700
        floor.sublayerTransform = depth
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    deinit {
        timer?.invalidate()
        reading?.cancel()
        seen.map(NotificationCenter.default.removeObserver)
    }

    /// One of each album, in the order of the songs, as its songs all have the same.
    static func covers(of songs: [Entry]) -> [String] {
        var known: Set<String> = [], found: [String] = []
        for song in songs where found.count < most * most {
            guard let art = song.art else { continue }
            let key = song.isLocal ? (song.album.isEmpty || song.isVideo ? art : song.album.lowercased() + "\n" + (art as NSString).deletingLastPathComponent) : song.artworkUrl ?? art
            if known.insert(key).inserted { found.append(art) }
        }
        return found
    }

    /// One cover alone is no grid.
    func show(_ covers: [String]) {
        guard covers != wanted else { return }
        wanted = covers
        reading?.cancel()
        guard covers.count > 1 else { return clear() }
        let side = Self.side(covers.count), scale = window?.backingScaleFactor ?? 2
        let pixels = Int(min(max((bounds.width > 0 ? bounds.width : 1000) / CGFloat(side) * scale / 3, 64), 128))
        reading = Task { [weak self] in
            // Few at a time, as what is in front of them counts for more.
            var found: [Int: CGImage] = [:], next = 0
            await withTaskGroup(of: (Int, CGImage?).self) { group in
                func add() {
                    guard next < covers.count else { return }
                    let place = next
                    next += 1
                    group.addTask(priority: .utility) {
                        let picture = await Artwork.shared.picture(for: covers[place], pixels > 128 ? .card : .row)
                        return (place, Task.isCancelled ? nil : picture.flatMap { Self.small($0, pixels) })
                    }
                }
                for _ in 0..<4 { add() }
                for await (place, picture) in group {
                    if let picture { found[place] = picture }
                    if !Task.isCancelled { add() }
                }
            }
            guard !Task.isCancelled, let self else { return }
            pictures = found.keys.sorted().compactMap { found[$0] }
            guard pictures.count > 1 else { return clear() }
            lay(anew: true)
            isShown = true
            Motion.appear(self, seconds: 0.4)
            appeared(true)
            run()
        }
    }

    private func clear() {
        pictures = []
        tiles.forEach { $0.removeFromSuperlayer() }
        (tiles, columns) = ([], 0)
        let was = isShown
        isShown = false
        run()
        if was { appeared(false) }
    }

    private static func side(_ count: Int) -> Int { min(max(Int(Double(count).squareRoot().rounded(.up)), 2), most) }

    /// As large as it is shown, as there can be very many.
    private nonisolated static func small(_ image: NSImage, _ pixels: Int) -> CGImage? {
        guard let whole = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = min(pixels, max(whole.width, whole.height))
        guard let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        canvas.interpolationQuality = .high
        let scale = CGFloat(side) / CGFloat(min(whole.width, whole.height)), wide = CGFloat(whole.width) * scale, tall = CGFloat(whole.height) * scale
        canvas.draw(whole, in: CGRect(x: (CGFloat(side) - wide) / 2, y: (CGFloat(side) - tall) / 2, width: wide, height: tall))
        guard let sharp = canvas.makeImage() else { return nil }
        // Only its colours and large shapes are left, as its letters would be read along with those of the page.
        let input = CIImage(cgImage: sharp)
        return softener.createCGImage(input.clampedToExtent().applyingGaussianBlur(sigma: Double(side) / 11), from: input.extent)
    }

    private nonisolated static let softener = CIContext(options: [.cacheIntermediates: false])

    // MARK: Laying it out

    override func layout() {
        super.layout()
        lay(anew: false)
    }

    private func lay(anew: Bool) {
        guard pictures.count > 1, bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let side = Self.side(pictures.count), cell = (bounds.width - CGFloat(side - 1) * Self.gap) / CGFloat(side)
        let rows = max(Int(((bounds.height + Self.gap) / (cell + Self.gap)).rounded(.up)), 1)
        // It grows from the middle of its top, so that no edge of it ever shows.
        let up = layer?.contentsAreFlipped() == true
        floor.anchorPoint = CGPoint(x: 0.5, y: up ? 0 : 1)
        floor.bounds = CGRect(origin: .zero, size: bounds.size)
        floor.position = CGPoint(x: bounds.midX, y: up ? 0 : bounds.height)
        if anew || side != columns || rows * side != tiles.count {
            columns = side
            tiles.forEach { $0.removeFromSuperlayer() }
            tiles = (0..<rows * side).map { place in
                let tile = CALayer()
                tile.contents = pictures[place % pictures.count]
                tile.contentsGravity = .resizeAspectFill
                tile.masksToBounds = true
                tile.minificationFilter = .trilinear
                floor.addSublayer(tile)
                return tile
            }
        }
        for (place, tile) in tiles.enumerated() {
            tile.bounds = CGRect(x: 0, y: 0, width: cell, height: cell)
            tile.position = spot(place, cell, up)
        }
    }

    private func spot(_ place: Int, _ cell: CGFloat, _ up: Bool) -> CGPoint {
        let down = (CGFloat(place / columns) + 0.5) * cell + CGFloat(place / columns) * Self.gap
        return CGPoint(x: (CGFloat(place % columns) + 0.5) * cell + CGFloat(place % columns) * Self.gap, y: up ? down : bounds.height - down)
    }

    // MARK: Moving

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        seen.map(NotificationCenter.default.removeObserver)
        seen = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.run() }
            }
        }
        run()
    }

    private var canMove: Bool { isShown && isInView && Motion.isOn && !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true }

    /// It only moves while it can be seen.
    private func run() {
        guard canMove != isRunning else { return }
        guard canMove else {
            timer?.invalidate()
            timer = nil
            floor.removeAnimation(forKey: "drift")
            return
        }
        let drift = CABasicAnimation(keyPath: "transform.scale")
        drift.fromValue = 1
        drift.toValue = 1.06
        drift.duration = 24
        drift.autoreverses = true
        drift.repeatCount = .infinity
        drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // It takes several frames to move by a pixel, and drawing all of them would be for nothing.
        drift.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
        floor.add(drift, forKey: "drift")
        timer = Timer.scheduledTimer(withTimeInterval: Self.every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        timer?.tolerance = 0.4
    }

    /// One in three trades places.
    func step() {
        guard canMove else { return run() }
        guard tiles.count > 1 else { return }
        let first = Int.random(in: 0..<tiles.count)
        if Int.random(in: 0..<3) == 0, let second = neighbour(of: first) { trade(first, second) } else { flip(tiles[first]) }
    }

    private func neighbour(of place: Int) -> Int? {
        [(place + 1) % columns == 0 ? nil : place + 1, place + columns].compactMap { $0 }.filter { $0 < tiles.count }.randomElement()
    }

    /// Turns edge-on, and comes round with another cover, rather one that is nowhere yet.
    func flip(_ tile: CALayer) {
        let shown = Set(tiles.map { ObjectIdentifier($0.contents as AnyObject) }), was = tile.contents as AnyObject
        let others = pictures.filter { $0 !== was }, unseen = others.filter { !shown.contains(ObjectIdentifier($0)) }
        guard let next = (unseen.isEmpty ? others : unseen).randomElement() else { return }
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.y")
        turn.values = [0, CGFloat.pi / 2, -CGFloat.pi / 2, 0]
        turn.keyTimes = [0, 0.5, 0.5, 1]
        turn.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.55, 0, 1, 0.45), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(controlPoints: 0, 0.55, 0.45, 1)]
        let change = CAKeyframeAnimation(keyPath: "contents")
        change.values = [was, next]
        change.keyTimes = [0, 0.5, 1]
        change.calculationMode = .discrete
        let both = CAAnimationGroup()
        both.animations = [turn, change]
        both.duration = 0.64
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.contents = next
        tile.add(both, forKey: "flip")
        CATransaction.commit()
    }

    private func trade(_ first: Int, _ second: Int) {
        let one = tiles[first], other = tiles[second], from = one.position, to = other.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (tile, start, end) in [(one, from, to), (other, to, from)] {
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = start
            slide.toValue = end
            slide.duration = 0.9
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
            tile.position = end
            tile.add(slide, forKey: "trade")
        }
        tiles.swapAt(first, second)
        CATransaction.commit()
    }
}
