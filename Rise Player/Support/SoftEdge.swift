import AppKit

/// What goes by under the top of a page is fainter the further up it is, and there is no line where that begins. From macOS 26 on the system
/// makes it soft as well, as it does under its own toolbars. Before that there is only the colour: a blur of our own is worked out anew for
/// every frame in which anything in the window moves, and for every one while the window is dragged.
@MainActor
final class SoftEdge {
    /// How far below what it is for it begins.
    static let reach: CGFloat = 34
    private let veil = CAGradientLayer()
    private let top = Through()

    /// Lets everything through to the page.
    private final class Through: NSView {
        var changed: () -> Void = {}
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        var moved: () -> Void = {}
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moved() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); changed() }
    }

    init() {
        top.layer = veil
        top.wantsLayer = true
        top.changed = { [weak self] in self?.paint() }
        // Which way is up depends on what it lies in.
        top.moved = { [weak self] in DispatchQueue.main.async { if let self { let frame = self.bounds; self.bounds = .zero; self.place(frame) } } }
        top.setAccessibilityElement(false)
        top.alphaValue = 0
        top.isHidden = true
    }

    /// Puts it over what goes by, and under the words that are over it.
    func lay(in view: NSView, under header: NSView) { view.addSubview(top, positioned: .below, relativeTo: header) }

    func show(_ isIt: Bool, animated: Bool) {
        let wanted: CGFloat = isIt ? 1 : 0
        guard aim != wanted else { return }
        aim = wanted
        tell()
        guard animated, Motion.isOn else {
            top.alphaValue = wanted
            top.isHidden = !isIt
            return
        }
        if isIt { top.isHidden = false }
        Motion.run(0.2, { self.top.animator().alphaValue = wanted }, then: { [weak self] in
            guard let self, self.aim == wanted else { return }
            top.isHidden = !isIt
        })
    }

    /// The system's own edge reaches as far down as this one.
    private func tell() { RootViewController.current?.edge.height = aim == 1 ? max(bounds.height - Self.reach, 0) : 0 }

    private var aim: CGFloat = 0
    private var bounds = NSRect.zero

    /// Over the top of what it lies in, this far down.
    func place(_ frame: NSRect) {
        guard frame != bounds else { return }
        bounds = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        top.frame = frame
        CATransaction.commit()
        if aim == 1 { tell() }
        paint()
    }

    /// The colour the page has there, for the words over it to be read.
    var colour: NSColor? { didSet { if colour != oldValue { paint() } } }

    private func paint() {
        top.effectiveAppearance.performAsCurrentDrawingAppearance {
            let plain = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? .black
            let page = colour?.usingColorSpace(.sRGB).flatMap { plain.blended(withFraction: $0.alphaComponent, of: $0.withAlphaComponent(1)) } ?? plain
            let most: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : SystemEdge.isThere ? 0.72 : 0.94
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            veil.colors = [1, 0.92, 0.6, 0.22, 0].map { page.withAlphaComponent(most * $0).cgColor }
            veil.locations = [0, 0.35, 0.62, 0.84, 1]
            let isDown = veil.contentsAreFlipped()
            veil.startPoint = CGPoint(x: 0, y: isDown ? 0 : 1)
            veil.endPoint = CGPoint(x: 0, y: isDown ? 1 : 0)
            CATransaction.commit()
        }
    }
}

/// Apple's soft edge, which is there under whatever lies over the top of a page. What lies there is empty, as the titles and buttons of a page
/// are part of it and move with it.
@MainActor
final class SystemEdge {
    static var isThere: Bool { if #available(macOS 26.1, *) { true } else { false } }
    private static let toolbar: CGFloat = 52
    private var room: NSLayoutConstraint?

    /// It lies over the page, and clicks and scrolling are for that.
    private final class Open: NSView {
        private weak var page: NSViewController?

        init(to page: NSViewController) {
            self.page = page
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let superview, let page = page?.view, let over = page.superview, frame.contains(point) else { return nil }
            return page.hitTest(over.convert(superview.convert(point, to: nil), from: nil))
        }
    }

    init(over item: NSSplitViewItem) {
        guard #available(macOS 26.1, *) else { return }
        let empty = NSSplitViewItemAccessoryViewController()
        empty.view = Open(to: item.viewController)
        empty.view.translatesAutoresizingMaskIntoConstraints = false
        empty.automaticallyAppliesContentInsets = false
        empty.preferredScrollEdgeEffectStyle = .soft
        room = empty.view.heightAnchor.constraint(equalToConstant: 0)
        room?.isActive = true
        item.addTopAlignedAccessoryViewController(empty)
    }

    /// From the top of the window down.
    var height: CGFloat = 0 { didSet { if height != oldValue { room?.constant = max(height - Self.toolbar, 0) } } }
}
