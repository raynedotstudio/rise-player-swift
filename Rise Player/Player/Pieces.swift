import AppKit

/// Controls that run a closure, for the player's panels and windows.
final class ClosureSlider: NSSlider {
    private var moved: (Double) -> Void = { _ in }
    override var toolTip: String? { didSet { Tips.watch(self) } }

    convenience init(_ name: String, _ range: ClosedRange<Double>, _ value: Double, step: Double = 0, moved: @escaping (Double) -> Void) {
        self.init(frame: .zero)
        self.moved = moved
        self.step = step
        minValue = range.lowerBound
        maxValue = range.upperBound
        doubleValue = value
        controlSize = .small
        isContinuous = true
        target = self
        action = #selector(changed)
        setAccessibilityLabel(name)
        toolTip = name
    }

    private var step = 0.0
    @objc private func changed() { moved(step > 0 ? (doubleValue / step).rounded() * step : doubleValue) }
}

final class ClosureSwitch: NSSwitch {
    private var turned: (Bool) -> Void = { _ in }

    convenience init(_ name: String, _ on: Bool, turned: @escaping (Bool) -> Void) {
        self.init(frame: .zero)
        self.turned = turned
        state = on ? .on : .off
        controlSize = .small
        target = self
        action = #selector(changed)
        setAccessibilityLabel(name)
    }

    @objc private func changed() { turned(state == .on) }
}

/// A pop-up button whose items are made as it opens, and that shows the one that is on.
final class ChoiceButton: NSPopUpButton, NSMenuDelegate {
    private var make: () -> [NSMenuItem] = { [] }

    convenience init(_ name: String, _ make: @escaping () -> [NSMenuItem]) {
        self.init(frame: .zero, pullsDown: false)
        self.make = make
        controlSize = .regular
        autoenablesItems = false
        setAccessibilityLabel(name)
        refresh()
        menu?.delegate = self
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func refresh() { menu.map(menuNeedsUpdate) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = make()
        items.forEach(menu.addItem)
        select(items.first { $0.state == .on } ?? items.first)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        // What was chosen may not have been taken, and some items only open something.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }
}

/// A small window beside the player, which there is one of.
@MainActor
final class ToolWindow {
    private let title: String
    private let size: NSSize
    private let least: NSSize?
    private let make: () -> NSViewController
    private(set) var panel: NSPanel?

    /// Without a least size it cannot be resized.
    init(_ title: String, size: NSSize, least: NSSize? = nil, make: @escaping () -> NSViewController) {
        self.title = title
        self.size = size
        self.least = least
        self.make = make
    }

    var isShown: Bool { panel?.isVisible ?? false }
    func toggle() { isShown ? panel?.close() : show() }

    func show() {
        let panel = panel ?? build()
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func build() -> NSPanel {
        let style: NSWindow.StyleMask = [.titled, .closable, .utilityWindow]
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: least == nil ? style : style.union(.resizable), backing: .buffered, defer: false)
        panel.title = title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentViewController = make()
        if let least { panel.contentMinSize = least; panel.setContentSize(size) }
        panel.center()
        panel.setFrameAutosaveName(title)
        return panel
    }
}

/// Rows of a name and its control, with the controls in one column.
@MainActor
func form(_ rows: [(String, NSView)]) -> NSGridView {
    let grid = NSGridView(views: rows.map { name, control in
        let name = label(name)
        name.setContentCompressionResistancePriority(.required, for: .horizontal)
        return [name, control]
    })
    grid.rowSpacing = 10
    grid.columnSpacing = 12
    grid.column(at: 0).xPlacement = .trailing
    grid.rowAlignment = .none
    for row in 0 ..< grid.numberOfRows { grid.row(at: row).yPlacement = .center }
    grid.column(at: 1).xPlacement = .fill
    return grid
}
