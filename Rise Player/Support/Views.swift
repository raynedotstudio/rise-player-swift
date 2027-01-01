import AppKit
import Combine

extension NSView {
    func add(_ views: NSView...) {
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
    }

    func fill(_ other: NSView, _ inset: CGFloat = 0) {
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: inset), trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -inset),
            topAnchor.constraint(equalTo: other.topAnchor, constant: inset), bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -inset),
        ])
    }

    func size(_ width: CGFloat?, _ height: CGFloat?) {
        if let width { widthAnchor.constraint(equalToConstant: width).isActive = true }
        if let height { heightAnchor.constraint(equalToConstant: height).isActive = true }
    }
}

func activate(_ constraints: NSLayoutConstraint...) { NSLayoutConstraint.activate(constraints) }

extension NSImage {
    /// Draws a symbol in one colour in the middle of a button. A button's own cell cuts symbols off at the top and
    /// bottom on displays that are not Retina.
    func draw(middleOf bounds: NSRect, _ colour: NSColor, in view: NSView) {
        let tinted = NSImage(size: size, flipped: false) { [self] all in
            draw(in: all)
            colour.set()
            all.fill(using: .sourceAtop)
            return true
        }
        // `alignmentRect` counts from the bottom, and a button is drawn from the top.
        let part = alignmentRect
        let below = view.isFlipped ? size.height - part.maxY : part.minY
        let at = NSPoint(x: bounds.midX - part.midX, y: bounds.midY - below - part.height / 2)
        tinted.draw(in: view.backingAlignedRect(NSRect(origin: at, size: size), options: .alignAllEdgesNearest), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

func symbol(_ name: String, _ size: CGFloat = 14, _ weight: NSFont.Weight = .regular) -> NSImage {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
    return image.withSymbolConfiguration(.init(pointSize: size, weight: weight)) ?? image
}

@MainActor
func label(_ text: String = "", _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ colour: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = Typeface.font(size, weight)
    field.textColor = colour
    field.lineBreakMode = .byTruncatingTail
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
}

func stack(_ axis: NSUserInterfaceLayoutOrientation, _ spacing: CGFloat, _ views: [NSView]) -> NSStackView {
    let stack = NSStackView(views: views)
    stack.orientation = axis
    stack.spacing = spacing
    stack.alignment = axis == .vertical ? .leading : .centerY
    return stack
}

/// A plain view whose layer colour follows light and dark.
class FillView: NSView {
    var colour: NSColor? { didSet { needsDisplay = true } }
    var corners: CGFloat = 0 { didSet { needsDisplay = true } }

    init(_ colour: NSColor? = nil, corners: CGFloat = 0) {
        self.colour = colour
        self.corners = corners
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = colour?.cgColor
        layer?.cornerRadius = corners
        layer?.cornerCurve = .continuous
    }
}

/// Fades from one colour to another, top to bottom.
final class GradientView: NSView {
    private let fade = CAGradientLayer()
    var colours: [NSColor] = [] { didSet { needsLayout = true } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(fade)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { needsLayout = true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        effectiveAppearance.performAsCurrentDrawingAppearance { fade.colors = colours.map(\.cgColor) }
        // Inside a table the layers are upside down.
        let flipped = fade.contentsAreFlipped()
        fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        CATransaction.commit()
    }
}

/// A picture that fills its frame, with a symbol while there is none.
final class CoverView: NSView {
    private let picture = CALayer()
    private let placeholder = NSImageView()
    private var task: Task<Void, Never>?
    /// It comes in with a fade when it had to be read first.
    private func arrive(_ found: NSImage?) {
        if Motion.isOn, window != nil, found != nil {
            let fade = CATransition()
            fade.duration = 0.22
            picture.add(fade, forKey: kCATransition)
        }
        image = found
    }

    private(set) var path: String?
    /// Null follows the setting for covers.
    var corners: CGFloat? { didSet { needsLayout = true } }
    var isRound = false { didSet { needsLayout = true } }
    var image: NSImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = image
            CATransaction.commit()
            placeholder.isHidden = image != nil
            imageChanged()
        }
    }
    var imageChanged: () -> Void = {}

    init(symbol name: String = "music.note") {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        layer?.addSublayer(picture)
        placeholder.contentTintColor = .tertiaryLabelColor
        placeholder.imageScaling = .scaleProportionallyUpOrDown
        self.symbol = name
        placeholder.image = RisePlayer.symbol(name, 40)
        add(placeholder)
        activate(placeholder.centerXAnchor.constraint(equalTo: centerXAnchor), placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
                 placeholder.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.38), placeholder.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.38))
    }

    required init?(coder: NSCoder) { fatalError() }

    var symbol = "" { didSet { if symbol != oldValue { placeholder.image = RisePlayer.symbol(symbol, 40) } } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        layer?.cornerRadius = isRound ? min(bounds.width, bounds.height) / 2 : corners ?? Theme.coverCorners(bounds.width)
        layer?.cornerCurve = isRound ? .circular : .continuous
        CATransaction.commit()
    }

    /// Shows what a card has, which can be a picture of its own or several covers.
    func show(_ item: GridItem) {
        guard item.picture != nil || !item.collage.isEmpty else { return show(item.art) }
        // What it has is no file's, so the next file is another whatever it is.
        path = "\0"
        task?.cancel()
        image = Artwork.shared.ready(item)
        guard image == nil else { return task = nil }
        task = Task { [weak self] in
            let found = await Artwork.shared.picture(for: item)
            guard !Task.isCancelled else { return }
            self?.arrive(found)
        }
    }

    /// Shows the cover of a file, once it is read.
    func show(_ path: String?, large: Bool = false) {
        guard path != self.path || (image == nil && task == nil) else { return }
        self.path = path
        task?.cancel()
        task = nil
        let ready = path.flatMap { Artwork.shared.ready($0, large: large) }
        // The cover of the last song stays until that of the next is read, rather than leave a hole between the two.
        if ready != nil || path == nil || !large || window == nil || image == nil { image = ready }
        guard let path, ready == nil else { return }
        task = Task { [weak self] in
            let found = await Artwork.shared.picture(for: path, large: large)
            guard !Task.isCancelled, self?.path == path else { return }
            // Asked again it may have one, as a stream says what it looks like once it plays.
            self?.task = nil
            self?.arrive(found)
        }
    }
}

/// A borderless button with a symbol, that lights up under the pointer.
class IconButton: NSButton {
    private var hovered = false { didSet { if hovered != oldValue { soften() } } }
    private let side: CGFloat
    private let points: CGFloat
    private var handler: () -> Void
    var isOn = false {
        didSet {
            contentTintColor = isOn ? Theme.accentForWords : tint
            isOn == oldValue ? needsDisplay = true : soften()
        }
    }
    private var name = ""
    /// What it looks like next fades in over what it looks like now.
    private func soften() {
        Motion.crossfade(self, seconds: 0.15)
        needsDisplay = true
    }
    var tint: NSColor = .labelColor { didSet { contentTintColor = isOn ? Theme.accentForWords : tint } }

    init(_ name: String, _ help: String, side: CGFloat = 34, points: CGFloat = 15, action: @escaping () -> Void) {
        self.side = side
        self.points = points
        handler = action
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        wantsLayer = true
        target = self
        self.action = #selector(pressed)
        contentTintColor = tint
        set(name, help)
        size(side, side)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ name: String, _ help: String) {
        if self.name != name {
            if !self.name.isEmpty { soften() }
            self.name = name
            image = symbol(name, points, .medium)
        }
        toolTip = help
        setAccessibilityLabel(help)
    }

    @objc func pressed() {
        Motion.bounce(self)
        handler()
    }
    /// What a secondary click on it opens, where that is not the menu of what it is on.
    var secondary: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { secondary?() ?? super.menu(for: event) }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    // With Keyboard Navigation on, Tab comes here too.
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if (hovered || isOn) && isEnabled {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : hovered ? 0.1 : 0.06).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let colour = contentTintColor ?? tint
        image?.draw(middleOf: bounds, isEnabled ? colour : colour.withAlphaComponent(0.3), in: self)
    }
}

/// The round accent button that plays and pauses.
final class PlayButton: NSButton {
    private let points: CGFloat
    private var follow: Set<AnyCancellable> = []

    init(side: CGFloat, points: CGFloat) {
        self.points = points
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        target = self
        action = #selector(pressed)
        size(side, side)
        let player = Player.shared
        player.$isPlaying.sink { [weak self] in self?.show($0) }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.needsDisplay = true }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() {
        Motion.bounce(self, to: 0.92)
        Player.shared.togglePause()
    }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    private func show(_ playing: Bool) {
        if image != nil { Motion.crossfade(self, seconds: 0.18) }
        image = symbol(playing ? "pause.fill" : "play.fill", points, .semibold)
        toolTip = playing ? "Pause" : "Play"
        setAccessibilityLabel(toolTip)
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent = Theme.accent
        (isHighlighted ? accent.blended(withFraction: 0.15, of: .black) ?? accent : accent).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        image?.draw(middleOf: bounds, accent.ink, in: self)
    }
}

/// A push button with a symbol and words, as in the rows above a page.
@MainActor
func commandButton(_ title: String, _ name: String, primary: Bool = false, action: @escaping () -> Void) -> NSButton {
    let button = ActionButton(title: " " + title, image: symbol(name, 12, .medium), handler: action)
    button.bezelStyle = .push
    button.controlSize = .large
    button.imagePosition = .imageLeading
    button.imageHugsTitle = true
    button.setAccessibilityLabel(title)
    if primary { button.bezelColor = .controlAccentColor }
    return button
}

final class ActionButton: NSButton {
    private var handler: () -> Void = {}

    convenience init(title: String, image: NSImage?, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.image = image
        self.handler = handler
        target = self
        action = #selector(pressed)
    }

    @objc private func pressed() { handler() }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem, NSMenuItemValidation {
    private var handler: () -> Void
    /// Brings its title and tick up to date and says whether it can be used, each time its menu opens. A menu
    /// that enables its own items goes by this, and not by `isEnabled`.
    var refresh: ((ActionItem) -> Bool)?

    init(_ title: String, _ name: String? = nil, on: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(pressed), keyEquivalent: "")
        target = self
        state = on ? .on : .off
        if let name { image = symbol(name, 13) }
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func pressed() { handler() }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { refresh?(self) ?? true }
}

extension NSMenuItem {
    /// Dimmed rather than left out, so that the menu bar always shows what there is.
    func enabled(_ can: Bool) -> NSMenuItem {
        isEnabled = can
        (self as? ActionItem)?.refresh = { _ in can }
        return self
    }
}

extension NSMenu {
    convenience init(_ items: [NSMenuItem]) {
        self.init()
        autoenablesItems = false
        items.forEach(addItem)
    }

    func drop(from view: NSView, above: Bool = false) {
        popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped == above ? 0 : view.bounds.height + (view.isFlipped ? 4 : 0)), in: view)
    }
}

func submenu(_ title: String, _ name: String? = nil, _ items: [NSMenuItem]) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    if let name { item.image = symbol(name, 13) }
    item.submenu = NSMenu(items)
    return item
}

/// What a page says when it has nothing to show.
final class EmptyView: NSView {
    init(_ name: String, _ title: String, _ message: String, button: NSButton? = nil) {
        super.init(frame: .zero)
        let picture = NSImageView(image: symbol(name, 52, .light))
        picture.contentTintColor = .tertiaryLabelColor
        let words = label(message, 13, .regular, .secondaryLabelColor)
        words.maximumNumberOfLines = 3
        words.lineBreakMode = .byWordWrapping
        words.alignment = .center
        words.preferredMaxLayoutWidth = 360
        let column = stack(.vertical, 8, [picture, label(title, 20, .semibold), words])
        column.alignment = .centerX
        column.setCustomSpacing(16, after: picture)
        if let button {
            column.addArrangedSubview(button)
            column.setCustomSpacing(18, after: words)
        }
        add(column)
        activate(column.centerXAnchor.constraint(equalTo: centerXAnchor), column.centerYAnchor.constraint(equalTo: centerYAnchor),
                 column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32))
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A column that starts at the top, for scroll views.
class FlippedView: NSView { override var isFlipped: Bool { true } }
