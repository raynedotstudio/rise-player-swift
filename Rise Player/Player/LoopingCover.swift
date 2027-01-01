import AppKit

/// A video of the core's, which any thread may hold.
private struct Loop: @unchecked Sendable { let video: OpaquePointer; let width, height: Int }

/// A cover that moves, for songs that have one: a short video without sound, over and over.
final class LoopingCover: NSView {
    /// Where the moving cover of a song is, for those parts of the app that know: a file, or an address
    /// that mpv can open.
    static var find: ((NowPlaying) async -> URL?)?

    private var video: OpaquePointer?
    private var size = (width: 0, height: 0)
    private var timer: Timer?
    private var path: String?
    private var turn = 0
    /// Told when the first picture of a video is there.
    var appeared: () -> Void = {}
    var isPlaying = true { didSet { if isPlaying != oldValue { play() } } }
    /// Nobody sees it while other windows cover this one, or it is in the Dock.
    private var isCovered = false { didSet { if isCovered != oldValue { play() } } }
    private var covering: Any?

    private let corners: CGFloat?

    /// Without corners of its own it has those of a cover.
    init(corners: CGFloat? = nil) {
        self.corners = corners
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    deinit { covering.map(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        covering.map(NotificationCenter.default.removeObserver)
        covering = nil
        isCovered = false
        guard let window else { return close() }
        covering = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: nil) { [weak self] note in
            MainActor.assumeIsolated { self?.isCovered = (note.object as? NSWindow)?.occlusionState.contains(.visible) == false }
        }
    }


    override func layout() {
        super.layout()
        layer?.cornerRadius = corners ?? Theme.coverCorners(bounds.width)
        layer?.cornerCurve = .continuous
    }

    func show(_ now: NowPlaying?) {
        guard now?.path != path else { return }
        close()
        path = now?.path
        guard let now, !now.isVideo, Motion.isOn, Settings.shared.bool("Library.AnimatedArt") else { return }
        let turn = turn
        Task { [weak self] in
            let near = await Task.detached { Self.beside(now.path) }.value
            var found = near
            if found == nil { found = await Self.find?(now) }
            guard let url = found, self?.turn == turn else { return }
            self?.open(url, turn)
        }
    }

    /// Shows a video that somebody has found already.
    func show(video url: URL?) {
        guard url?.absoluteString != path else { return }
        close()
        path = url?.absoluteString
        if let url { open(url, turn) }
    }

    /// Some keep one beside the songs of an album.
    private nonisolated static func beside(_ path: String) -> URL? {
        guard !path.contains("://") else { return nil }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        return ["cover.mp4", "cover.webm", "cover.mov", "cover.gif"].map(folder.appendingPathComponent).first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func open(_ url: URL, _ turn: Int) {
        Task { [weak self] in
            let opened = await Task.detached { () -> Loop? in
                let data = url.isFileURL ? (try? Data(contentsOf: url)) ?? Data() : Data()
                var width: UInt32 = 0, height: UInt32 = 0
                var video: OpaquePointer?
                let status = data.withUnsafeBytes { bytes in
                    rise_video_loop_open(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, url.isFileURL ? "" : url.absoluteString, 1080, { _, why in
                        if let why { NSLog("A moving cover failed: %@", String(cString: why)) }
                    }, nil, &width, &height, &video)
                }
                guard status == 0, let video, width > 0, height > 0 else { rise_video_loop_close(video); return nil }
                return Loop(video: video, width: Int(width), height: Int(height))
            }.value
            guard let opened else { return }
            guard let self, self.turn == turn, window != nil else { return rise_video_loop_close(opened.video) }
            video = opened.video
            size = (opened.width, opened.height)
            play()
        }
    }

    private func play() {
        guard let video else { return }
        // The first picture is there for when it is seen again.
        let moves = isPlaying && !(isCovered && !isHidden)
        _ = rise_video_loop_play(video, moves)
        timer?.invalidate()
        timer = !moves ? nil : Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
    }

    private func step() {
        guard let video, !isHiddenOrHasHiddenAncestor || isHidden else { return }
        var pixels = Data(count: size.width * size.height * 4), isNew = false
        let status = pixels.withUnsafeMutableBytes { rise_video_loop_take(video, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &isNew) }
        guard status == 0, isNew else { return }
        layer?.contents = Bitmap.image(pixels, size.width, size.height, isOpaque: true)
        guard isHidden else { return }
        if Motion.isOn {
            let fade = CATransition()
            fade.duration = 0.4
            superview?.layer?.add(fade, forKey: "appear")
        }
        isHidden = false
        if isCovered { play() }
        appeared()
    }

    private func close() {
        turn += 1
        path = nil
        timer?.invalidate()
        timer = nil
        if let video { DispatchQueue.global().async { rise_video_loop_close(video) } }
        video = nil
        isHidden = true
        layer?.contents = nil
    }
}
