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

/// What a sheet is in, which Escape shuts wherever the keys go. While words are written they have it first.
class SheetView: NSView {
    private let close: () -> Void

    init(_ close: @escaping () -> Void) {
        self.close = close
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown, event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty, !(window?.firstResponder is NSText) else { return false }
        close()
        return true
    }
}

@MainActor
func label(_ text: String = "", _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ colour: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = Typeface.font(size, weight)
    field.textColor = colour
    field.lineBreakMode = .byTruncatingTail
    // What is cut off is shown whole under the pointer.
    field.allowsExpansionToolTips = true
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
    /// Only there while there is no picture, as each has a drawing of its own.
    private var placeholder: NSImageView?
    private var waiting: DispatchWorkItem?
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
    /// How large it is shown, which is how large it is read.
    var pictureSize = Artwork.Size.card
    var image: NSImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = image?.drawn
            CATransaction.commit()
            hold()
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
        self.symbol = name
        hold()
    }

    /// Something in place of the picture. One that is on its way mostly comes before this would be seen.
    private func hold() {
        waiting?.cancel()
        waiting = nil
        guard image == nil, !isResting else {
            placeholder?.removeFromSuperview()
            placeholder = nil
            return
        }
        guard placeholder == nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.place() } }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func place() {
        guard image == nil, placeholder == nil, !isResting else { return }
        let made = NSImageView(image: RisePlayer.symbol(symbol, 40))
        made.contentTintColor = .tertiaryLabelColor
        made.imageScaling = .scaleProportionallyUpOrDown
        made.translatesAutoresizingMaskIntoConstraints = false
        addSubview(made, positioned: .below, relativeTo: nil)
        activate(made.centerXAnchor.constraint(equalTo: centerXAnchor), made.centerYAnchor.constraint(equalTo: centerYAnchor),
                 made.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.38), made.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.38))
        placeholder = made
    }

    private var isResting = false

    required init?(coder: NSCoder) { fatalError() }

    var symbol = "" { didSet { if symbol != oldValue { placeholder?.image = RisePlayer.symbol(symbol, 40) } } }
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

    /// One that waits to be used again keeps no picture.
    func rest() {
        task?.cancel()
        (task, path) = (nil, nil)
        isResting = true
        image = nil
    }

    /// Shows what a card has, which can be a picture of its own or several covers.
    func show(_ item: GridItem) {
        guard item.picture != nil || !item.collage.isEmpty else { return show(item.art) }
        isResting = false
        // What it has is no file's, so the next file is another whatever it is.
        path = "\0"
        task?.cancel()
        image = Artwork.shared.ready(item, pictureSize)
        guard image == nil else { return task = nil }
        task = Task { [weak self, pictureSize] in
            let found = await Artwork.shared.picture(for: item, pictureSize)
            guard !Task.isCancelled else { return }
            self?.arrive(found)
        }
    }

    /// Shows the cover of a file, once it is read.
    func show(_ path: String?) {
        let size = pictureSize, large = size == .large
        if isResting {
            isResting = false
            hold()
        }
        guard path != self.path || (image == nil && task == nil) else { return }
        self.path = path
        task?.cancel()
        task = nil
        let ready = path.flatMap { Artwork.shared.ready($0, size) }
        // The cover of the last song stays until that of the next is read, rather than leave a hole between the two.
        // Until a large one is read, the small one that is at hand does.
        if ready != nil || path == nil || !large || window == nil || image == nil { image = ready ?? (large ? path.flatMap { Artwork.shared.ready($0, .card) } : nil) }
        guard let path, ready == nil else { return }
        task = Task { [weak self] in
            let found = await Artwork.shared.picture(for: path, size)
            guard !Task.isCancelled, self?.path == path else { return }
            // Asked again it may have one, as a stream says what it looks like once it plays.
            self?.task = nil
            self?.arrive(found)
        }
    }
}

/// The system keeps the part of a view that could be seen as it got its tooltip, which is often none yet, and shows the tooltip
/// nowhere else. So the views are looked at now and then while something happens, and told again where another part can be seen.
@MainActor
enum Tips {
    /// Each with the part it was last told for.
    private static let views = NSMapTable<NSView, NSValue>.weakToStrongObjects()
    private static var seen: Any?
    private static var last = 0.0

    static func watch(_ view: NSView) {
        if views.object(forKey: view) == nil { views.setObject(NSValue(rect: .zero), forKey: view) }
        guard seen == nil else { return }
        seen = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                guard now - last > 0.5 else { return }
                last = now
                mend()
            }
        }
    }

    static func mend() {
        for case let view as NSView in views.keyEnumerator().allObjects where view.window?.isVisible == true && !view.isHiddenOrHasHiddenAncestor {
            guard let words = view.toolTip else { continue }
            // What can be seen of a view reaches past its own edges where nothing clips it.
            let part = view.visibleRect.intersection(view.bounds)
            guard !part.isEmpty, let area = view.trackingAreas.first(where: { $0.owner.map { String(describing: type(of: $0)).contains("ToolTip") } == true }), area.rect != part else { continue }
            // The system may leave out a little more, and telling it over and over would never let the words come up.
            guard area.rect.isEmpty || views.object(forKey: view)?.rectValue != part else { continue }
            views.setObject(NSValue(rect: part), forKey: view)
            view.toolTip = nil
            view.toolTip = words
        }
    }
}

extension NSColor {
    /// For the symbols of buttons that can be pressed. What the system gives them in a bar looks as if they could not.
    static let controlInk = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .white : .black.withAlphaComponent(0.85) }
}

/// A button with a symbol, whose border the system shows under the pointer, as in the bars of its own apps.
class IconButton: NSButton {
    private var points: CGFloat
    private var handler: () -> Void
    /// The system's own glass, for a button that lies over a picture. Before macOS 26 it is a plain round one.
    func overPicture() {
        showsBorderOnlyWhileMouseInside = false
        if #available(macOS 26.0, *) {
            bezelStyle = .glass
            borderShape = .circle
        } else {
            bezelStyle = .circular
        }
    }

    func resize(_ side: CGFloat, points: CGFloat) {
        guard points != self.points else { return }
        self.points = points
        for one in constraints where one.firstItem === self && one.secondItem == nil && [.width, .height].contains(one.firstAttribute) { one.constant = side }
        paint()
    }

    /// What it stands for is on, or open.
    var isOn = false { didSet { paint() } }
    private var name = ""
    var tint: NSColor = .controlInk { didSet { paint() } }
    /// Its colour while it is on, where the accent could not be read.
    var onTint: NSColor?

    /// Always with a colour, as the system draws the symbols of such buttons faintly otherwise.
    private func paint() {
        state = isOn ? .on : .off
        let plain = symbol(name, points, .medium), colour = isOn ? onTint ?? Theme.accentForWords : tint
        image = plain.withSymbolConfiguration(.init(pointSize: points, weight: .medium).applying(.init(paletteColors: [colour]))) ?? plain
    }

    init(_ name: String, _ help: String, side: CGFloat = 34, points: CGFloat = 15, action: @escaping () -> Void) {
        self.points = points
        handler = action
        super.init(frame: .zero)
        setButtonType(.pushOnPushOff)
        bezelStyle = .accessoryBarAction
        controlSize = side < 27 ? .small : side < 31 ? .regular : .large
        showsBorderOnlyWhileMouseInside = true
        if #available(macOS 26.0, *) { borderShape = .circle }
        imagePosition = .imageOnly
        target = self
        self.action = #selector(pressed)
        set(name, help)
        size(side, side)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ name: String, _ help: String) {
        if self.name != name {
            if !self.name.isEmpty { Motion.crossfade(self, seconds: 0.15) }
            self.name = name
            paint()
        }
        self.help = help
        dress()
        setAccessibilityLabel(help)
    }

    private var help = ""
    /// What a press does now, where that is more than what the button is called.
    var hint: String? { didSet { dress() } }
    /// The command it runs, whose key is shown after the words.
    var command: String? { didSet { dress() } }

    private func dress() {
        let words = hint ?? help, tip = command.map { Shortcuts.tip(words, $0) } ?? words
        if toolTip != tip { toolTip = tip }
    }

    @objc func pressed() {
        Motion.bounce(self)
        handler()
        // A press alone turns nothing on.
        state = isOn ? .on : .off
    }
    /// What a secondary click on it opens, where that is not the menu of what it is on.
    var secondary: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { secondary?() ?? super.menu(for: event) }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override var toolTip: String? { didSet { Tips.watch(self) } }

    /// The key may have been changed since.
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); dress() }
}

/// Plays and pauses: a round one in the colour of what plays, which grows under the pointer and springs when it is pressed.
final class PlayButton: NSButton {
    private var side: CGFloat
    private static let raised: CGFloat = 1.12
    private(set) var isRaised = false
    override var toolTip: String? { didSet { Tips.watch(self) } }
    private var follow: Set<AnyCancellable> = []

    init(side: CGFloat) {
        self.side = side
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        target = self
        action = #selector(pressed)
        size(side, side)
        let player = Player.shared
        player.$isPlaying.sink { [weak self] in self?.show($0) }.store(in: &follow)
        player.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.paint() }.store(in: &follow)
    }

    required init?(coder: NSCoder) { fatalError() }

    func resize(_ side: CGFloat) {
        guard side != self.side else { return }
        self.side = side
        for one in constraints where one.firstItem === self && one.secondItem == nil && [.width, .height].contains(one.firstAttribute) { one.constant = side }
        paint()
    }

    @objc private func pressed() {
        Motion.bounce(self, to: 0.92)
        Player.shared.togglePause()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Not the one of its tooltip, which is the system's.
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        // The small player is used from other apps too.
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, window is PopOutPanel ? .activeAlways : .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { raise(isEnabled) }
    override func mouseExited(with event: NSEvent) { raise(false) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); layer?.removeAnimation(forKey: "spring"); isRaised = false }

    private func raise(_ up: Bool) {
        guard isRaised != up else { return }
        isRaised = up
        Motion.spring(self, to: up ? Self.raised : 1)
    }

    /// As sharp at its largest as it is otherwise.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window { layer?.contentsScale = window.backingScaleFactor * Self.raised }
    }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    private func show(_ playing: Bool) {
        if image != nil { Motion.crossfade(self, seconds: 0.18) }
        self.playing = playing
        paint()
        setAccessibilityLabel(playing ? "Pause" : "Play")
        toolTip = Shortcuts.tip(playing ? "Pause" : "Play", "playPause")
    }

    private var playing = false

    /// The system's own symbol, in the colour of what plays.
    private func paint() {
        let accent = Theme.accent
        image = NSImage(systemSymbolName: playing ? "pause.circle.fill" : "play.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: side * 0.9, weight: .regular).applying(.init(paletteColors: [accent.ink, accent])))
    }
}

/// A push button with a symbol and words, as in the rows above a page.
@MainActor
func commandButton(_ title: String, _ name: String, primary: Bool = false, action: @escaping () -> Void) -> NSButton {
    let button = ActionButton(title: " " + title, image: symbol(name, 12, .medium), handler: action)
    button.name = title
    button.symbolName = name
    button.bezelStyle = .push
    button.controlSize = .large
    button.imagePosition = .imageLeading
    button.imageHugsTitle = true
    button.setAccessibilityLabel(title)
    if primary { button.bezelColor = .controlAccentColor }
    return button
}

/// A pull-down button, whose items are made as it opens. Its first item is what the button itself says.
final class PullButton: NSPopUpButton, NSMenuDelegate {
    private(set) var name = ""
    private(set) var symbolName = ""
    private(set) var items: () -> [NSMenuItem] = { [] }

    convenience init(_ name: String, _ symbolName: String, _ items: @escaping () -> [NSMenuItem]) {
        self.init(frame: .zero, pullsDown: true)
        (self.name, self.symbolName, self.items) = (name, symbolName, items)
        bezelStyle = .push
        controlSize = .large
        autoenablesItems = false
        addItem(withTitle: name)
        itemArray.first?.image = symbol(symbolName, 12, .medium)
        imagePosition = .imageLeading
        menu?.delegate = self
        setAccessibilityLabel(name)
        toolTip = name
    }

    /// Without it there is room for more of them, where they are pictures alone.
    var hasArrow = true {
        didSet {
            guard hasArrow != oldValue else { return }
            (cell as? NSPopUpButtonCell)?.arrowPosition = hasArrow ? .arrowAtCenter : .noArrow
            invalidateIntrinsicContentSize()
        }
    }

    /// A button whose menu has only its own title opens nothing, so the items are there before it is pressed on.
    private var isFilled = false
    private func fill() { if let menu { isFilled = false; menuNeedsUpdate(menu); isFilled = true } }

    override func mouseDown(with event: NSEvent) { fill(); super.mouseDown(with: event) }
    override func performClick(_ sender: Any?) { fill(); super.performClick(sender) }
    override func accessibilityPerformPress() -> Bool { fill(); return super.accessibilityPerformPress() }

    override var toolTip: String? { didSet { Tips.watch(self) } }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Those that were made for this press are still good.
        if isFilled { return isFilled = false }
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        items().forEach(menu.addItem)
    }
}

/// How wide buttons are with their words. To ask one is slow, as it lays itself out for that, and each page asks
/// for all of its buttons several times.
@MainActor
enum ButtonWidths {
    private static var known: [String: CGFloat] = [:]

    static func worded(_ button: NSButton) -> CGFloat { width(button, .imageLeading) }

    static func width(_ button: NSButton, _ position: NSControl.ImagePosition) -> CGFloat {
        let key = "\(position.rawValue)|\((button as? PullButton)?.hasArrow ?? false)|\(type(of: button))|\(button.title)|\(button.font?.fontName ?? "")|\(button.font?.pointSize ?? 0)|\(button.controlSize.rawValue)|\(button.bezelStyle.rawValue)|\(button.image?.size.width ?? 0)|\(button.isBordered)|\(button.imageHugsTitle)"
        if let width = known[key] { return width }
        let was = button.imagePosition
        button.imagePosition = position
        defer { button.imagePosition = was }
        let width = button.intrinsicContentSize.width
        if known.count > 500 { known = [:] }
        known[key] = width
        return width
    }
}

final class ActionButton: NSButton {
    private var handler: () -> Void = {}
    fileprivate(set) var name = ""
    fileprivate(set) var symbolName = ""

    convenience init(title: String, image: NSImage?, handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.image = image
        self.handler = handler
        target = self
        action = #selector(pressed)
    }

    @objc private func pressed() { handler() }

    override var toolTip: String? { didSet { Tips.watch(self) } }

    /// One with a picture alone says in a tooltip what it is called.
    override func setAccessibilityLabel(_ name: String?) {
        super.setAccessibilityLabel(name)
        if title.trimmingCharacters(in: .whitespaces).isEmpty { toolTip = name }
    }

    /// And so does one that lost its words for want of room.
    override var imagePosition: NSControl.ImagePosition {
        didSet {
            let words = title.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty, imagePosition != oldValue else { return }
            if imagePosition == .imageOnly { toolTip = toolTip ?? words } else if toolTip == words { toolTip = nil }
        }
    }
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
        symbolName = name
    }

    private var symbolName: String?
    /// Made when its menu is opened, as most never are.
    override var image: NSImage? {
        get {
            if let name = symbolName {
                symbolName = nil
                super.image = symbol(name, 13)
            }
            return super.image
        }
        set {
            symbolName = nil
            super.image = newValue
        }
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

    /// A menu that opens where it is asked for, rather than from the menu bar: only what can be done now, and without keys.
    static func brief(_ items: [NSMenuItem]) -> NSMenu { NSMenu(trimmed(items)) }

    private static func trimmed(_ items: [NSMenuItem]) -> [NSMenuItem] {
        var left: [NSMenuItem] = []
        for item in items {
            if item.isSeparatorItem {
                if left.last?.isSeparatorItem == false { left.append(item) }
                continue
            }
            // Words that say how things are have nothing to do, and stay.
            guard item.isEnabled || (item.action == nil && item.submenu == nil) else { continue }
            item.keyEquivalent = ""
            // One with a delegate fills itself.
            if let below = item.submenu, below.delegate == nil {
                let all = below.items
                below.removeAllItems()
                let rest = trimmed(all)
                if rest.isEmpty { continue }
                rest.forEach(below.addItem)
            }
            left.append(item)
        }
        if left.last?.isSeparatorItem == true { left.removeLast() }
        return left
    }

    /// Its items, for another menu.
    var taken: [NSMenuItem] {
        let all = items
        removeAllItems()
        return all
    }

    func drop(from view: NSView, above: Bool = false) {
        // A button that is out of sight was pressed from the toolbar.
        if view.visibleRect.isEmpty, view.window != nil {
            popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped == above ? 0 : view.bounds.height + (view.isFlipped ? 4 : 0)), in: view)
    }
}

final class SubmenuItem: NSMenuItem {
    fileprivate var symbolName: String?
    override var image: NSImage? {
        get {
            if let name = symbolName {
                symbolName = nil
                super.image = symbol(name, 13)
            }
            return super.image
        }
        set {
            symbolName = nil
            super.image = newValue
        }
    }
}

/// A menu that is long to make, and is only made once it is opened.
final class LaterMenu: NSMenu, NSMenuDelegate {
    private let make: () -> [NSMenuItem]
    init(_ make: @escaping () -> [NSMenuItem]) {
        self.make = make
        super.init(title: "")
        autoenablesItems = false
        delegate = self
    }
    required init(coder: NSCoder) { fatalError() }
    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        make().forEach(addItem)
    }
    /// It has no keys of its own, and would be made to look for them each time one is pressed.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}

@MainActor
func submenu(_ title: String, _ name: String? = nil, _ items: [NSMenuItem]) -> NSMenuItem {
    let item = SubmenuItem(title: title, action: nil, keyEquivalent: "")
    item.symbolName = name
    item.submenu = NSMenu(items)
    return item
}

/// What a page says when it has nothing to show.
final class EmptyView: NSView {
    convenience init(_ name: String, _ title: String, _ message: String, button: NSButton? = nil) {
        self.init(symbol(name, 52, .light), title, message, button: button)
    }

    init(_ image: NSImage, _ title: String, _ message: String, button: NSButton? = nil) {
        super.init(frame: .zero)
        let picture = NSImageView(image: image)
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
