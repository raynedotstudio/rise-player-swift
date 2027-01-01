import AppKit
import IOSurface

/// The picture of the video that is open. The core draws it into memory the window server can show as it is.
final class Screen: @unchecked Sendable {
    private let handle: OpaquePointer
    private let work = DispatchQueue(label: "studio.rayne.rise.screen", qos: .userInteractive)
    private var surfaces: [IOSurface] = []
    private var turn = 0
    private var size = (width: 0, height: 0)
    private let lock = NSLock()
    private var isDrawing = false
    private var isClosed = false

    /// Has to be there before a video is opened, as mpv asks for it then.
    init?(_ engine: Engine) {
        var out: OpaquePointer?
        var onCard = false
        guard rise_screen_open(engine.handle, { _, why in
            NSLog("The video screen failed: %@", why.map { String(cString: $0) } ?? "")
        }, nil, &onCard, &out) == 0, let out else { return nil }
        handle = out
        self.engine = engine
    }

    func show(_ isShown: Bool) { _ = rise_screen_show(handle, isShown) }

    /// Has the picture drawn again while the video stands still. mpv only does so when something about
    /// it is different, so it is moved by less than anybody can see.
    func refresh() {
        nudged.toggle()
        engine?.call("set", ["name": "video-pan-x", "value": nudged ? "0.00001" : "0"])
    }

    private var nudged = false
    private weak var engine: Engine?

    /// Draws at this size, and hands over the picture if there is a new one. Frames that come while
    /// one is drawn are left out.
    func draw(width: Int, height: Int, then: @escaping @MainActor (IOSurface) -> Void) {
        let free = lock.withLock { () -> Bool in
            guard !isDrawing, !isClosed else { return false }
            isDrawing = true
            return true
        }
        guard free, width > 15, height > 0 else {
            if free { lock.withLock { isDrawing = false } }
            return
        }
        work.async { [self] in
            defer { lock.withLock { isDrawing = false } }
            // Rows of sixteen pixels' width have no gaps after them, which the core counts on.
            if size != (width, height) {
                size = (width, height)
                surfaces = (0 ..< 3).compactMap { _ in
                    IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: width * 4, .pixelFormat: kCVPixelFormatType_32BGRA])
                }
                DispatchQueue.main.async { [self] in refresh() }
            }
            guard surfaces.count == 3 else { return }
            let surface = surfaces[turn]
            var isNew = false
            surface.lock(options: [], seed: nil)
            let status = rise_screen_read(handle, surface.baseAddress.assumingMemoryBound(to: UInt8.self), width * height * 4, UInt32(width), UInt32(height), &isNew)
            surface.unlock(options: [], seed: nil)
            guard status == 0, isNew else { return }
            turn = (turn + 1) % 3
            DispatchQueue.main.async { MainActor.assumeIsolated { then(surface) } }
        }
    }

    /// To be called before the player is shut down.
    func close() {
        lock.withLock { isClosed = true }
        work.sync { rise_screen_close(handle) }
    }
}

/// The video, wherever it is shown. Only one may be on screen at a time, as each picture is given once.
final class VideoView: NSView {
    private var link: CADisplayLink?
    private let picture = CALayer()
    private var sphere: SphereRenderer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .black
        picture.contentsGravity = .resizeAspect
        picture.isOpaque = true
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
        Player.shared.screen?.refresh()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        sphere?.layer.frame = bounds
        CATransaction.commit()
    }

    /// What is seen right now, for a 360° video.
    func snapshot() -> CGImage? {
        guard let sphere, let view = LookAround.shared.view else { return nil }
        return sphere.picture(view, width: 1920, height: max(Int(1920 * bounds.height / max(bounds.width, 1)), 1))
    }

    @objc private func step() {
        guard !isHiddenOrHasHiddenAncestor, let screen = Player.shared.screen else { return }
        let size = convertToBacking(bounds).size
        guard let view = LookAround.shared.now() else {
            if let sphere { sphere.layer.removeFromSuperlayer(); self.sphere = nil; picture.isHidden = false }
            return screen.draw(width: Int(size.width) / 16 * 16, height: Int(size.height)) { [weak self] surface in self?.picture.contents = surface }
        }
        if sphere == nil, let made = SphereRenderer() {
            sphere = made
            made.layer.frame = bounds
            layer?.addSublayer(made.layer)
            picture.isHidden = true
            screen.refresh()
        }
        // The whole of the film is needed, though only a part of it is seen.
        let film = Player.shared.videoSize
        let shrink = min(4096 / max(film.width, 1), 1)
        screen.draw(width: Int(film.width * shrink) / 16 * 16, height: Int(film.height * shrink)) { [weak self] surface in self?.sphere?.show(surface, of: film) }
        sphere?.draw(view, size: size)
    }
}
