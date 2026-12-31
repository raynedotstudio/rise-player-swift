import AppKit

/// The bar as it will be, in little: every button is where it stands, and can be dragged to where it should.
final class ControlsPreview: NSView {
    typealias Section = TransportLayout.Section

    var arrangement = TransportLayout.current { didSet { fill() } }
    var chosen: (control: String, section: Section)? { didSet { items.forEach { $0.isChosen = $0.id == chosen?.control } } }
    /// Which part of the bar is open under it.
    var section = Section.left { didSet { needsDisplay = true } }
    var pick: (String, Section) -> Void = { _, _ in }
    var openSection: (Section) -> Void = { _ in }
    var drop: (String, Section, Int) -> Void = { _, _, _ in }

    private var items: [ControlItem] = []
    private var boxes: [Section: NSRect] = [:]
    private let dots = NSImageView(image: symbol("ellipsis", 14, .medium))
    private let line = FillView(.controlAccentColor, corners: 1)

    init() {
        super.init(frame: .zero)
        registerForDraggedTypes([ControlsEditor.dragged])
        addSubview(dots)
        line.isHidden = true
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Preview")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func fill() {
        items.forEach { $0.removeFromSuperview() }
        items = [Section.left, .center, .right].flatMap { section in arrangement.shown(section).map { id in ControlItem(id, section) { [weak self] in self?.pick(id, section) } } }
        for item in items {
            item.isChosen = item.id == chosen?.control
            addSubview(item, positioned: .below, relativeTo: line)
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let parts: [Section] = [.left, .center, .right], gap: CGFloat = 6, end: CGFloat = 36
        let room = bounds.width - end - 3 * gap - 3 * 8
        let counts = parts.map { section in items.filter { $0.section == section }.count }
        // An empty part still has room for something to be dropped on it.
        let empties = CGFloat(counts.filter { $0 == 0 }.count) * 28
        let side = min(28, floor((room - empties) / CGFloat(max(items.count, 1))))
        let spare = max(room - empties - side * CGFloat(items.count), 0) / 3
        var x: CGFloat = 0
        for (section, count) in zip(parts, counts) {
            let inside = count == 0 ? 28 : side * CGFloat(count), width = inside + spare + 8
            boxes[section] = NSRect(x: x, y: 0, width: width, height: bounds.height)
            // They stand in their part as they do on the bar.
            var at = x + 4 + (section == .left ? 0 : section == .center ? spare / 2 : spare)
            for item in items where item.section == section {
                item.frame = NSRect(x: at, y: (bounds.height - 30) / 2, width: side, height: 30)
                at += side
            }
            x += width + gap
        }
        boxes[.overflow] = NSRect(x: bounds.width - end, y: 0, width: end, height: bounds.height)
        dots.frame = boxes[.overflow]!
    }

    override func draw(_ dirtyRect: NSRect) {
        for (part, box) in boxes {
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
            NSColor.quaternarySystemFill.setFill()
            path.fill()
            (part == section ? NSColor.controlAccentColor : .separatorColor).setStroke()
            path.stroke()
        }
    }

    override func viewDidEndLiveResize() { needsDisplay = true }
    override func mouseUp(with event: NSEvent) { openSection(part(at: convert(event.locationInWindow, from: nil))) }

    // MARK: Dropping on it

    private func part(at point: NSPoint) -> Section {
        func away(_ box: NSRect) -> CGFloat { max(box.minX - point.x, point.x - box.maxX, 0) }
        return Section.allCases.min { away(boxes[$0] ?? .zero) < away(boxes[$1] ?? .zero) } ?? .left
    }

    /// Where something let go here would stand, counted without itself.
    private func place(_ control: String, at point: NSPoint) -> (section: Section, index: Int, x: CGFloat) {
        let section = part(at: point), box = boxes[section] ?? .zero
        let others = items.filter { $0.section == section && $0.id != control }
        let index = section == .overflow ? Int.max >> 1 : others.filter { $0.frame.midX < point.x }.count
        guard section != .overflow, !others.isEmpty else { return (section, index, box.midX) }
        return (section, index, index < others.count ? others[index].frame.minX : others.last!.frame.maxX)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let control = sender.draggingPasteboard.string(forType: ControlsEditor.dragged) else { return [] }
        line.frame = NSRect(x: place(control, at: convert(sender.draggingLocation, from: nil)).x - 1, y: 4, width: 2, height: bounds.height - 8)
        line.isHidden = false
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { line.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { line.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        line.isHidden = true
        guard let control = sender.draggingPasteboard.string(forType: ControlsEditor.dragged) else { return false }
        let to = place(control, at: convert(sender.draggingLocation, from: nil))
        drop(control, to.section, to.index)
        return true
    }
}

/// One button of the preview.
private final class ControlItem: NSView, NSDraggingSource {
    let id: String
    let section: TransportLayout.Section
    private let pressed: () -> Void
    private var start: NSPoint?
    var isChosen = false { didSet { needsDisplay = true; setAccessibilitySelected(isChosen) } }

    init(_ id: String, _ section: TransportLayout.Section, _ pressed: @escaping () -> Void) {
        self.id = id
        self.section = section
        self.pressed = pressed
        super.init(frame: .zero)
        let name = TransportLayout.controls[id]?.name ?? id
        toolTip = name
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func accessibilityPerformPress() -> Bool { pressed(); return true }

    override func draw(_ dirtyRect: NSRect) {
        let round = NSRect(x: bounds.midX - 13, y: bounds.midY - 13, width: 26, height: 26), isPlay = id == "Play"
        if isPlay {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: round).fill()
        }
        if isChosen {
            NSColor.controlAccentColor.withAlphaComponent(isPlay ? 1 : 0.25).set()
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 1), xRadius: 7, yRadius: 7)
            isPlay ? shape.stroke() : shape.fill()
        }
        symbol(TransportLayout.controls[id]?.symbol ?? "circle", isPlay ? 12 : 13, .medium).draw(middleOf: bounds, isPlay ? .white : .labelColor, in: self)
    }

    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { if start != nil { pressed() }; start = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let from = start, hypot(event.locationInWindow.x - from.x, event.locationInWindow.y - from.y) > 4 else { return }
        start = nil
        let writer = NSPasteboardItem(), item = NSDraggingItem(pasteboardWriter: writer)
        writer.setString(id, forType: ControlsEditor.dragged)
        let picture = bitmapImageRepForCachingDisplay(in: bounds).map { rep -> NSImage in
            cacheDisplay(in: bounds, to: rep)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
            return image
        }
        item.setDraggingFrame(bounds, contents: picture)
        beginDraggingSession(with: [item], event: event, source: self)
        alphaValue = 0.35
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { alphaValue = 1 }
}
