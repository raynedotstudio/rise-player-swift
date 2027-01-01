import AppKit
import Combine

/// What the core draws to the music. It hears the music through the Mac, which the listener has to allow
/// once, so one is only made after they have asked for a visualiser.
final class VisualiserView: NSView {
    private var visual: OpaquePointer?
    private var link: CADisplayLink?
    private let work = DispatchQueue(label: "studio.rayne.rise.visualiser", qos: .userInteractive)
    private var frames: UInt64 = 0
    /// Only used by `work`.
    private let pictures = Frames()
    private var isReading = false
    private var isOpening = false
    private var follow: Set<AnyCancellable> = []
    private let media = MediaVisualiser()
    /// When it last drew something, and for which visualiser it was started again since.
    private var alive = CACurrentMediaTime()
    private var restartedFor: String?
    private var shows = ""
    private var isStuck = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
        layer?.actions = ["contents": NSNull()]
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Visualiser")
        add(media)
        media.fill(self)
        media.isHidden = true
        let changes = [Visuals.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(), Player.shared.$isPlaying.removeDuplicates().map { _ in () }.eraseToAnyPublisher(), Player.shared.$now.map { _ in () }.eraseToAnyPublisher()]
        Publishers.MergeMany(changes).receive(on: RunLoop.main).sink { [weak self] in self?.tell() }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window == nil ? close() : open()
        tell()
    }

    override func viewDidHide() { super.viewDidHide(); tell() }
    override func viewDidUnhide() { super.viewDidUnhide(); open(); tell() }

    private func open() {
        guard visual == nil, !isOpening, window != nil, !isHiddenOrHasHiddenAncestor, Hearing.isWanted, !Visuals.isMedia(Visuals.shared.chosen) else { return }
        isOpening = true
        work.async { [weak self] in
            var made: OpaquePointer?, surface: UnsafeMutableRawPointer?
            let status = rise_visual_open(&made, &surface)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.window != nil, status == 0, let made else {
                        self?.isOpening = false
                        return DispatchQueue.global().async { rise_visual_close(made) }
                    }
                    self.isOpening = false
                    self.visual = made
                    self.frames = 0
                    self.alive = CACurrentMediaTime()
                    self.tell()
                    self.needsLayout = true
                    self.link = self.displayLink(target: self, selector: #selector(self.step))
                    self.link?.add(to: .main, forMode: .common)
                }
            }
        }
    }

    private func close() {
        link?.invalidate()
        link = nil
        guard let visual else { return }
        self.visual = nil
        layer?.contents = nil
        work.async { [pictures] in
            rise_visual_close(visual)
            pictures.clear()
        }
    }

    /// The core gives up for good once one could not be drawn, and passes over what is chosen next.
    private func restart() {
        close()
        open()
    }

    private func tell() {
        let chosen = Visuals.shared.chosen, isMedia = Visuals.isMedia(chosen)
        media.isHidden = !isMedia
        isMedia && window != nil ? media.show(Player.shared.now, isCanvas: chosen == "SpotifyCanvas") : media.rest()
        if chosen != shows {
            shows = chosen
            restartedFor = nil
            alive = CACurrentMediaTime()
            if isStuck {
                isStuck = false
                return restart()
            }
        }
        // One that draws to the music needs a lot of memory, which a picture or a video has no use for.
        if isMedia { return close() }
        guard let visual else { return open() }
        let player = Player.shared
        let now: JSON = ["song": player.now?.path ?? "", "isPlaying": player.isPlaying, "isShown": !isMedia && !isHiddenOrHasHiddenAncestor]
        _ = rise_visual_change(visual, Core.text(Visuals.shared.look.merging(now) { $1 }))
    }

    override func layout() {
        super.layout()
        guard let visual, bounds.width > 0 else { return }
        _ = rise_visual_resize(visual, Float(bounds.width), Float(bounds.height), Float(window?.backingScaleFactor ?? 2))
    }

    /// Starts it once more when nothing comes, and says so when that does not help either.
    private func look() {
        guard Player.shared.isPlaying, !Visuals.isMedia(shows), !isStuck else { return alive = CACurrentMediaTime() }
        guard CACurrentMediaTime() - alive > 2.5 else { return }
        alive = CACurrentMediaTime()
        if restartedFor != shows {
            restartedFor = shows
            restart()
        } else {
            isStuck = true
            Notices.show("This visualiser can’t be drawn on this Mac", (shows as NSString).deletingPathExtension, symbol: "waveform.slash")
        }
    }

    @objc private func step() {
        guard let visual, !isReading, !isHiddenOrHasHiddenAncestor else { return }
        let count = rise_visual_frames(visual)
        guard count != frames else { return look() }
        alive = CACurrentMediaTime()
        frames = count
        isReading = true
        work.async { [weak self, pictures] in
            var width: UInt32 = 0, height: UInt32 = 0
            _ = rise_visual_read(visual, nil, 0, &width, &height)
            let wide = width, high = height
            // One that changed its size in between is left out.
            let image = pictures.next(Int(wide), Int(high)) { rise_visual_read(visual, $0, $1, &width, &height) == 0 && width == wide && height == high }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.isReading = false
                    if let self, let image, self.visual == visual { self.layer?.contents = image }
                }
            }
        }
    }
}
