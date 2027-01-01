import AppKit

/// The visualisers that are not drawn: photos of the artists, which drift slowly and fade into each other, or the
/// looping video Spotify has for the song. Without either there is the soft cover of the song.
final class MediaVisualiser: NSView {
    private static let stays = 11.0, fades = 1.6
    private let backdrop = CALayer()
    private let photos = [CALayer(), CALayer()]
    private let around = LoopingCover(corners: 0), canvas = LoopingCover(corners: 0)
    private let shade = NSVisualEffectView()
    private var pictures: [String] = []
    private var at = 0, front = 0, turn = 0
    private var isInward = false
    private var shown: String?
    private var coverOf: String?
    private var next: Timer?
    private var canvasWidth: NSLayoutConstraint?
    /// The photos of an artist, while the app runs.
    private static var known: [String: [String]] = [:]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
        let back = NSView(), front = NSView()
        for holder in [back, front] { holder.wantsLayer = true }
        shade.material = .fullScreenUI
        shade.blendingMode = .withinWindow
        shade.state = .active
        shade.appearance = NSAppearance(named: .darkAqua)
        for each in [backdrop] + photos {
            each.contentsGravity = .resizeAspectFill
            each.masksToBounds = true
            each.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
        }
        back.layer?.addSublayer(backdrop)
        for photo in photos {
            photo.opacity = 0
            front.layer?.addSublayer(photo)
        }
        add(back, around, shade, front, canvas)
        for view in [back, around, shade, front] { view.fill(self) }
        // These videos are made for a phone held upright.
        let width = canvas.widthAnchor.constraint(equalToConstant: 0)
        canvasWidth = width
        activate(canvas.centerXAnchor.constraint(equalTo: centerXAnchor), canvas.topAnchor.constraint(equalTo: topAnchor), canvas.bottomAnchor.constraint(equalTo: bottomAnchor), width)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        // In a window that is not much wider than the video, it takes all of it.
        canvasWidth?.constant = bounds.width <= bounds.height * 0.8 ? bounds.width : bounds.height * 9 / 16
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for each in [backdrop] + photos {
            each.bounds = bounds
            each.position = NSPoint(x: bounds.midX, y: bounds.midY)
        }
        CATransaction.commit()
    }

    func rest() {
        next?.invalidate()
        next = nil
        guard shown != nil else { return }
        turn += 1
        shown = nil
        around.show(video: nil)
        canvas.show(video: nil)
        photos.forEach { $0.removeAllAnimations(); $0.opacity = 0; $0.contents = nil }
    }

    func show(_ now: NowPlaying?, isCanvas: Bool) {
        guard let now, !now.isVideo else { return rest() }
        if coverOf != now.path {
            coverOf = now.path
            Task {
                let image = await Artwork.shared.picture(for: now.path, .large)
                if coverOf == now.path { backdrop.contents = image?.drawn }
            }
        }
        // The photos go on from one song to the next by the same artists.
        let names = Library.shared.recent().flatMap { catalog in catalog.rows(for: [now.path]).first.map(catalog.artists) }?.filter { !$0.isEmpty } ?? []
        let artists = names.isEmpty ? [now.artist].filter { !$0.isEmpty } : names
        let wanted = isCanvas ? "video\n" + now.path : "photos\n" + artists.joined(separator: "\n")
        guard wanted != shown else { return }
        shown = wanted
        turn += 1
        let turn = turn
        Task {
            if isCanvas {
                let video = await LivingCovers.songVideo(title: now.title, artist: now.artist, path: now.path)
                guard turn == self.turn else { return }
                show(photos: [])
                around.show(video: video)
                canvas.show(video: video)
            } else {
                var found: [String] = []
                for artist in artists.prefix(4) { found += await Self.photos(of: artist) }
                guard turn == self.turn else { return }
                around.show(video: nil)
                canvas.show(video: nil)
                show(photos: found)
            }
        }
    }

    private static func photos(of artist: String) async -> [String] {
        if let there = known[artist] { return there }
        guard Settings.shared.bool("Internet.ArtistArt"), Streaming.isOnline else { return [] }
        async let one = ServiceInfo.picture(artist: artist)
        let many = Streaming.isOn ? await Streaming.shared.ask([String].self, "artistPictures", ["name": artist]) ?? [] : []
        let all = many + [await one].compactMap { $0 }
        // It may only have been the connection.
        if !all.isEmpty { known[artist] = all }
        return all
    }

    private func show(photos found: [String]) {
        pictures = found
        next?.invalidate()
        next = nil
        guard !found.isEmpty else { return photos.forEach { fade($0, to: 0) } }
        // Not always the same one first.
        at = Int.random(in: 0..<found.count)
        showNext()
    }

    /// Reads the next one behind what is shown, and fades to it once it is there.
    private func showNext() {
        guard !pictures.isEmpty, window != nil else { return }
        at = (at + 1) % pictures.count
        let wanted = pictures[at], turn = turn
        Task {
            let image = wanted.hasPrefix("/") ? await Task.detached { NSImage.shared(file: wanted, atMost: 1920) }.value : await Artwork.shared.picture(for: wanted, .large)
            guard turn == self.turn else { return }
            guard let image else {
                pictures.removeAll { $0 == wanted }
                return showNext()
            }
            let back = 1 - front, photo = photos[back]
            photo.contents = image.drawn
            // The newer one is on top, so that nothing shines through the two of them.
            photo.zPosition = 1
            photos[front].zPosition = 0
            photo.opacity = 0
            drift(photo)
            fade(photo, to: 1)
            front = back
            wait()
        }
    }

    private func wait() {
        guard pictures.count > 1 || Motion.isOn else { return }
        next = Timer.scheduledTimer(withTimeInterval: Self.stays, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.showNext() } }
    }

    private func fade(_ photo: CALayer, to level: Float) {
        guard photo.opacity != level else { return }
        let from = photo.presentation()?.opacity ?? photo.opacity
        photo.opacity = level
        guard Motion.isOn else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = level
        fade.duration = Self.fades
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        photo.add(fade, forKey: "fade")
    }

    /// In and out by turns, each another way.
    private func drift(_ photo: CALayer) {
        photo.removeAnimation(forKey: "drift")
        guard Motion.isOn else { return }
        isInward.toggle()
        let angle = CGFloat.random(in: 0..<2 * .pi), sizes: (CGFloat, CGFloat) = isInward ? (1.04, 1.16) : (1.16, 1.04)
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = CATransform3DMakeScale(sizes.0, sizes.0, 1)
        move.toValue = CATransform3DScale(CATransform3DMakeTranslation(cos(angle) * bounds.width * 0.018, sin(angle) * bounds.height * 0.018, 0), sizes.1, sizes.1, 1)
        // It is still moving while the next one fades in over it.
        move.duration = Self.stays + Self.fades * 2
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        photo.add(move, forKey: "drift")
    }
}
