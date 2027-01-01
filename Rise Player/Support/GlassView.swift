import AppKit

/// A floating panel: Liquid Glass where macOS has it, and a blurred one with a thin edge before macOS 26.
final class GlassView: NSView {
    private let panel: NSView
    private var colour: FillView?
    var cornerRadius: CGFloat = 0 { didSet { shape() } }
    var tint: NSColor? { didSet { paint() } }
    /// Lets more of what is under it through. Only for controls over a picture, which needs to be darkened a little there.
    var isClear = false {
        didSet { if #available(macOS 26.0, *), let glass = panel as? NSGlassEffectView { glass.style = isClear ? .clear : .regular } }
    }

    init() {
        if #available(macOS 26.0, *), !GlassView.isPlain {
            panel = NSGlassEffectView()
        } else {
            let blur = NSVisualEffectView()
            blur.material = .popover
            blur.blendingMode = .withinWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 1
            panel = blur
        }
        super.init(frame: .zero)
        add(panel)
        // It has no size yet when it is made, and what is in it can have a fixed one.
        activate(panel.topAnchor.constraint(equalTo: topAnchor), panel.leadingAnchor.constraint(equalTo: leadingAnchor),
                 panel.trailingAnchor.constraint(equalTo: trailingAnchor).with(.init(999)), panel.bottomAnchor.constraint(equalTo: bottomAnchor).with(.init(999)))
        if !isGlass {
            let fill = FillView(.clear)
            panel.add(fill)
            fill.fill(panel)
            colour = fill
            wantsLayer = true
            let shade = NSShadow()
            shade.shadowColor = .black.withAlphaComponent(0.25)
            shade.shadowBlurRadius = 12
            shade.shadowOffset = NSSize(width: 0, height: -3)
            shadow = shade
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Debug builds show what macOS 15 gets when this is set, for looking at it on a newer one.
    private static let isPlain: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["RISE_PLAIN_PANELS"] != nil
        #else
        return false
        #endif
    }()

    /// Shows what is in it and nothing of itself.
    var isBare = false {
        didSet {
            guard isBare != oldValue else { return }
            if #available(macOS 26.0, *), let glass = panel as? NSGlassEffectView {
                // What is in it can't be seen without it, so that moves out.
                let inside = glass.contentView
                if isBare { held = inside; glass.contentView = nil; inside.map(hold) } else if let held { self.held = nil; held.removeFromSuperview(); show(held) }
                glass.isHidden = isBare
            } else if let blur = panel as? NSVisualEffectView {
                blur.state = isBare ? .inactive : .active
                blur.material = isBare ? .sidebar : .popover
                blur.blendingMode = isBare ? .behindWindow : .withinWindow
                blur.layer?.borderWidth = isBare ? 0 : 1
            }
        }
    }
    private var held: NSView?

    private func hold(_ view: NSView) {
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        view.fill(self)
    }

    private var isGlass: Bool { !(panel is NSVisualEffectView) }

    /// What was in it can go somewhere else.
    func clear() { if #available(macOS 26.0, *), let glass = panel as? NSGlassEffectView { glass.contentView = nil } }

    func show(_ view: NSView) {
        if #available(macOS 26.0, *), let glass = panel as? NSGlassEffectView {
            glass.contentView = view
        } else {
            panel.add(view)
            view.fill(panel)
        }
    }

    private func shape() {
        if #available(macOS 26.0, *), let glass = panel as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
        } else {
            panel.layer?.cornerRadius = cornerRadius
        }
    }

    private func paint() {
        if #available(macOS 26.0, *), let glass = panel as? NSGlassEffectView {
            glass.tintColor = tint
        } else {
            colour?.colour = tint?.withAlphaComponent(0.3) ?? .clear
        }
    }

    override func updateLayer() {
        super.updateLayer()
        if !isGlass { panel.layer?.borderColor = NSColor.separatorColor.cgColor }
    }

    override var wantsUpdateLayer: Bool { !isGlass }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
