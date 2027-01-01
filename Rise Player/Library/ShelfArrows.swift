import AppKit

/// Buttons at the end of a shelf's title that go along the shelf, for a mouse that only scrolls up and down.
/// They are away while all of the shelf is in view.
final class ShelfArrows: NSStackView {
    private weak var watched: NSClipView?
    private var watch: [NSObjectProtocol] = []
    private let find: () -> NSScrollView?
    private var back: IconButton!, on: IconButton!

    init(_ find: @escaping () -> NSScrollView?) {
        self.find = find
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 2
        back = IconButton("chevron.left", "Previous", side: 24, points: 11) { [weak self] in self?.go(-1) }
        on = IconButton("chevron.right", "Next", side: 24, points: 11) { [weak self] in self?.go(1) }
        addArrangedSubview(back)
        addArrangedSubview(on)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { watch.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // The shelf has its scroll view once its cards are placed, which is when its grid tells.
        var above = superview
        while let view = above, !(view is ShelfGrid) { above = view.superview }
        (above as? ShelfGrid)?.arrows.add(self)
        DispatchQueue.main.async { [weak self] in self?.look() }
    }

    override func layout() {
        super.layout()
        look()
    }

    /// Finds the shelf again, which the layout may have made anew.
    func look() {
        guard let clip = find()?.contentView else { return tell() }
        if clip !== watched {
            watch.forEach(NotificationCenter.default.removeObserver)
            watched = clip
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            clip.documentView?.postsFrameChangedNotifications = true
            let centre = NotificationCenter.default
            let told: (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.tell() } }
            watch = [centre.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main, using: told),
                     centre.addObserver(forName: NSView.frameDidChangeNotification, object: clip, queue: .main, using: told),
                     centre.addObserver(forName: NSView.frameDidChangeNotification, object: clip.documentView, queue: .main, using: told)]
        }
        tell()
    }

    private var room: CGFloat { watched.map { ($0.documentView?.frame.width ?? 0) + $0.contentInsets.left + $0.contentInsets.right - $0.bounds.width } ?? 0 }

    private func tell() {
        let room = room, at = watched?.bounds.minX ?? 0
        let shown: CGFloat = room > 1 ? 1 : 0
        if alphaValue != shown { alphaValue = shown }
        back.isEnabled = room > 1 && at > 1 - (watched?.contentInsets.left ?? 0)
        on.isEnabled = room > 1 && at < room - 1 - (watched?.contentInsets.left ?? 0)
    }

    private func go(_ way: CGFloat) {
        guard let clip = watched, let scroll = clip.enclosingScrollView else { return }
        let least = -clip.contentInsets.left
        let to = NSPoint(x: min(max(clip.bounds.minX + way * max(clip.bounds.width - 120, 160), least), least + max(room, 0)), y: clip.bounds.minY)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isOn ? 0.35 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(to)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                scroll.reflectScrolledClipView(clip)
                self?.tell()
            }
        }
    }
}

/// A collection whose shelves go sideways without a scroller, which would cover the words under the cards.
class ShelfGrid: NSCollectionView {
    private var bars: [NSKeyValueObservation] = []
    /// The buttons of its shelves, which look for them again whenever they may be others.
    let arrows = NSHashTable<ShelfArrows>.weakObjects()

    override func layout() {
        super.layout()
        guard arrows.count > 0 else { return }
        DispatchQueue.main.async { [weak self] in self?.arrows.allObjects.forEach { $0.look() } }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard let shelf = subview as? NSScrollView else { return }
        shelf.hasHorizontalScroller = false
        shelf.drawsBackground = false
        // The layout leaves room for the sidebars already, and they go on under those.
        shelf.automaticallyAdjustsContentInsets = false
        shelf.contentInsets = NSEdgeInsets()
        // The layout puts it back whenever it sets a shelf up.
        bars.append(shelf.observe(\.hasHorizontalScroller) { shelf, _ in
            MainActor.assumeIsolated { if shelf.hasHorizontalScroller { shelf.hasHorizontalScroller = false } }
        })
    }

    /// Where the cards of a section scroll sideways.
    func shelf(_ section: Int) -> NSScrollView? {
        for path in indexPathsForVisibleItems() where path.section == section {
            if let own = item(at: path)?.view.enclosingScrollView, own.documentView !== self { return own }
        }
        return nil
    }
}
