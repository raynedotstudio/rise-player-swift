import AppKit

/// Does something slow, such as reading a file, without holding up the window.
func away<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { answer in
        DispatchQueue.global(qos: .userInitiated).async { answer.resume(with: Result(catching: work)) }
    }
}

/// The same with one of the core's functions that need no handle. Null when it says so, or fails.
func askCore(_ method: String, _ args: JSON = [:]) -> Any? { (try? Core.call(method, args)).flatMap(Core.object) }

/// Whether there is room for a file, and leave to write it.
enum Room {
    static func free(at path: String) -> Int64? {
        let near = FileManager.default.fileExists(atPath: path) ? path : (path as NSString).deletingLastPathComponent
        return (try? URL(fileURLWithPath: near).resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init)
    }

    /// Why this file or folder cannot be written to, in words. Null when it can.
    static func problem(_ path: String, needs: Int64 = 0) -> String? {
        let name = (path as NSString).lastPathComponent
        if FileManager.default.fileExists(atPath: path), !FileManager.default.isWritableFile(atPath: path) { return "“\(name)” is locked, or you aren't allowed to change it." }
        if let free = free(at: path), free < needs { return "There isn't enough room on the disk of “\(name)”." }
        return nil
    }
}

/// The windows of the tools. Tests show them elsewhere.
@MainActor
enum ToolWindows {
    static var show: (NSWindow, Bool) -> Void = { window, takesKeys in
        if takesKeys { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil) }
    }

    /// The window that a sheet belongs to.
    static var main: NSWindow? { RootViewController.current?.view.window }
}

/// Things that take a while: converting, copying a disc, copying to and from a device. They have a small
/// window of their own, so that the listener can go on with something else.
@MainActor
final class Activity: NSObject {
    static let shared = Activity()

    /// One of them, which may be told and asked from any thread.
    final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        fileprivate let row: ActivityRow

        @MainActor fileprivate init(_ row: ActivityRow) { self.row = row }

        /// Whether the listener wants it to end.
        var isStopped: Bool { lock.withLock { stopped } }
        fileprivate func stop() { lock.withLock { stopped = true } }

        /// `percent` is null while it cannot be told.
        func tell(_ detail: String, _ percent: Double?) {
            DispatchQueue.main.async { MainActor.assumeIsolated { self.row.tell(detail, percent) } }
        }

        @MainActor func finish(_ message: String, reveal files: [String] = []) { row.end(message, files, failed: false) }
        @MainActor func fail(_ message: String) { row.end(message, [], failed: true) }
    }

    private let column = stack(.vertical, 0, [])
    private lazy var idle = label("Nothing is being converted or copied.", 13, .regular, .secondaryLabelColor)
    private(set) var window: NSPanel?

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        panel.title = "Activity"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.minSize = NSSize(width: 340, height: 110)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let inside = FlippedView()
        scroll.documentView = inside
        inside.add(column)
        inside.translatesAutoresizingMaskIntoConstraints = false
        column.fill(inside)
        let holder = NSView()
        holder.add(scroll, idle)
        scroll.fill(holder)
        activate(inside.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), inside.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
                 inside.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                 idle.centerXAnchor.constraint(equalTo: holder.centerXAnchor), idle.centerYAnchor.constraint(equalTo: holder.centerYAnchor))
        panel.contentView = holder
        panel.center()
        panel.setFrameAutosaveName("Activity")
        return panel
    }

    func show(takesKeys: Bool = true) {
        let panel = window ?? make()
        window = panel
        idle.isHidden = !column.arrangedSubviews.isEmpty
        ToolWindows.show(panel, takesKeys)
    }

    func start(_ title: String, symbol name: String) -> Job {
        // What is done makes room for what comes.
        for case let row as ActivityRow in column.arrangedSubviews where row.isOver { row.removeFromSuperview() }
        let row = ActivityRow(title, name)
        let job = Job(row)
        row.stop = { job.stop() }
        row.gone = { [weak self] in self?.idle.isHidden = self?.column.arrangedSubviews.isEmpty == false }
        column.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        show(takesKeys: false)
        return job
    }

    /// Asks all of them to end, which they do once they have tidied up after themselves.
    func stopAll() {
        for case let row as ActivityRow in column.arrangedSubviews where !row.isOver { row.stop() }
    }

    var isBusy: Bool { column.arrangedSubviews.contains { ($0 as? ActivityRow)?.isOver == false } }
}

private final class ActivityRow: NSView {
    private let detail = label("Starting…", 11, .regular, .secondaryLabelColor)
    private let bar = NSProgressIndicator()
    private var button: IconButton!
    private var files: [String] = []
    private let title: String
    private let line: NSStackView
    fileprivate var stop: () -> Void = {}
    fileprivate var gone: () -> Void = {}
    fileprivate private(set) var isOver = false

    init(_ title: String, _ name: String) {
        self.title = title
        let picture = NSImageView(image: symbol(name, 20))
        picture.contentTintColor = .secondaryLabelColor
        let heading = label(title, 13, .medium)
        heading.lineBreakMode = .byTruncatingMiddle
        bar.isIndeterminate = true
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 100
        line = stack(.vertical, 4, [heading, bar, detail])
        super.init(frame: .zero)
        button = IconButton("xmark.circle.fill", "Cancel", side: 24, points: 14) { [weak self] in self?.pressed() }
        button.tint = .secondaryLabelColor
        button.refusesFirstResponder = false
        detail.maximumNumberOfLines = 3
        detail.lineBreakMode = .byWordWrapping
        let edge = NSBox()
        edge.boxType = .separator
        add(picture, line, button, edge)
        picture.size(28, 28)
        activate(picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), picture.centerYAnchor.constraint(equalTo: centerYAnchor),
                 line.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10), line.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -10),
                 line.topAnchor.constraint(equalTo: topAnchor, constant: 10), line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
                 bar.widthAnchor.constraint(equalTo: line.widthAnchor),
                 button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14), button.centerYAnchor.constraint(equalTo: centerYAnchor),
                 edge.leadingAnchor.constraint(equalTo: line.leadingAnchor), edge.trailingAnchor.constraint(equalTo: trailingAnchor), edge.bottomAnchor.constraint(equalTo: bottomAnchor))
        bar.setAccessibilityLabel(title)
        bar.startAnimation(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func tell(_ words: String, _ percent: Double?) {
        guard !isOver else { return }
        detail.stringValue = words
        if let percent {
            if bar.isIndeterminate {
                bar.stopAnimation(nil)
                bar.isIndeterminate = false
            }
            bar.doubleValue = percent
        }
    }

    func end(_ message: String, _ files: [String], failed: Bool) {
        isOver = true
        self.files = files
        bar.isHidden = true
        detail.stringValue = message
        detail.textColor = failed ? .systemRed : .secondaryLabelColor
        if files.isEmpty { button.set("xmark.circle.fill", "Remove from List") } else { button.set("magnifyingglass.circle.fill", "Show in Finder") }
        button.isEnabled = true
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: "\(title). \(message)"])
    }

    private func pressed() {
        if !isOver {
            stop()
            button.isEnabled = false
            detail.stringValue = "Cancelling…"
        } else if files.isEmpty {
            removeFromSuperview()
            gone()
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(files.map { URL(fileURLWithPath: $0) })
        }
    }
}

/// A row of a form: its name, and what it holds.
@MainActor
func formGrid(_ rows: [(String, NSView)], width: CGFloat = 112) -> NSGridView {
    let grid = NSGridView(views: rows.map { name, view in
        let words = label(name, 13, .regular, .secondaryLabelColor)
        words.alignment = .right
        words.setContentCompressionResistancePriority(.required, for: .horizontal)
        if view.accessibilityLabel()?.isEmpty ?? true { view.setAccessibilityLabel(name) }
        return [words, view]
    })
    grid.rowSpacing = 8
    grid.columnSpacing = 10
    grid.rowAlignment = .firstBaseline
    if grid.numberOfColumns > 0 {
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = width
        grid.column(at: 1).xPlacement = .fill
    }
    return grid
}

/// Text that can be selected and copied, but not changed.
@MainActor
func valueText(_ text: String) -> NSTextField {
    let field = label(text)
    field.isSelectable = true
    field.maximumNumberOfLines = 4
    field.lineBreakMode = .byWordWrapping
    return field
}

/// A column of things that scrolls once there is no room for them.
@MainActor
func scrollingColumn(_ views: [NSView], spacing: CGFloat = 18, inset: CGFloat = 20) -> NSScrollView {
    let column = stack(.vertical, spacing, views)
    let inside = FlippedView()
    inside.translatesAutoresizingMaskIntoConstraints = false
    inside.add(column)
    column.fill(inside, inset)
    views.forEach { $0.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.documentView = inside
    activate(inside.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), inside.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
             inside.topAnchor.constraint(equalTo: scroll.contentView.topAnchor))
    return scroll
}
