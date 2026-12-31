import AppKit

/// A floating panel: Liquid Glass where macOS has it, and a blurred one with a thin edge before macOS 26.
final class GlassView: NSView {
    private let panel: NSView
    private var colour: FillView?
    var cornerRadius: CGFloat = 0 { didSet { shape() } }
    var tint: NSColor? { didSet { paint() } }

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
        panel.fill(self)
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

    private var isGlass: Bool { !(panel is NSVisualEffectView) }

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
