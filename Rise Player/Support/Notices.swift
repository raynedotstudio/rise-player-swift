import AppKit

/// Short messages over the window, which go away by themselves.
@MainActor
enum Notices {
    enum Kind { case info, error }

    private static weak var area: NSView?
    private static var column = NSStackView()
    private static var place: [NSLayoutConstraint] = []
    private static var observer: Any?
    private static var isAtBottom: Bool { Settings.shared.bool("Player.NoticeAtBottom") }

    static func attach(to view: NSView) {
        column = stack(.vertical, 8, [])
        column.alignment = .centerX
        area = view
        view.add(column)
        activate(column.centerXAnchor.constraint(equalTo: view.centerXAnchor), column.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
                 column.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32))
        settle()
        observer = NotificationCenter.default.addObserver(forName: .settingChanged, object: "Player.NoticeAtBottom", queue: .main) { _ in
            MainActor.assumeIsolated { settle() }
        }
    }

    /// Under the toolbar, or over the media bar.
    private static func settle() {
        guard let area else { return }
        NSLayoutConstraint.deactivate(place)
        place = [isAtBottom ? column.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -124) : column.topAnchor.constraint(equalTo: area.topAnchor, constant: 60)]
        NSLayoutConstraint.activate(place)
    }

    /// A warning sign makes it an error, which waits to be closed and has its message ready to copy.
    static func show(_ title: String, _ message: String, symbol name: String, kind: Kind? = nil, action: String? = nil, handler: @escaping () -> Void = {}) {
        let kind = kind ?? (name.hasPrefix("exclamationmark") ? .error : .info)
        let notice = Notice(title, message, name, kind, action, handler)
        let seconds = Settings.shared.int("Player.NoticeTimeoutSeconds")
        put(notice)
        if seconds > 0, kind == .info { notice.close(after: Double(action == nil ? seconds : seconds * 2)) }
    }

    static func error(_ title: String, _ message: String) { show(title, message, symbol: "exclamationmark.triangle.fill", kind: .error) }

    /// For work that takes a while. It stays until it is told how that ended; without a `cancel` it cannot be stopped.
    static func progress(_ title: String, _ message: String = "", symbol name: String = "clock", cancel: (() -> Void)? = nil) -> Notice {
        let notice = Notice(title, message, name, .info, nil, {}, progress: true, cancel: cancel)
        put(notice)
        return notice
    }

    private static func put(_ notice: Notice) {
        guard area != nil else { return }
        // Work that goes on is not pushed out by messages.
        let passing = column.arrangedSubviews.compactMap { $0 as? Notice }.filter { !$0.isWorking }
        if passing.count > 2 { passing.first?.removeFromSuperview() }
        if isAtBottom { column.insertArrangedSubview(notice, at: 0) } else { column.addArrangedSubview(notice) }
        notice.alphaValue = 0
        Motion.run(0.2, { notice.animator().alphaValue = 1 })
        notice.announce()
    }
}

/// One message on its panel.
final class Notice: NSView {
    private let heading: NSTextField
    private let body: NSTextField
    private let picture: NSImageView
    private let bar = NSProgressIndicator()
    private let known = NSProgressIndicator()
    private let buttons = stack(.horizontal, 4, [])
    private var cancel: (() -> Void)?
    private(set) var isWorking: Bool
    private var going: DispatchWorkItem?
    private var stay = 0.0

    fileprivate init(_ title: String, _ message: String, _ name: String, _ kind: Notices.Kind, _ action: String?, _ handler: @escaping () -> Void,
                     progress: Bool = false, cancel: (() -> Void)? = nil) {
        heading = label(title, 13, .semibold)
        body = label(message, 12, .regular, .secondaryLabelColor)
        picture = NSImageView(image: symbol(name, 17, .medium))
        isWorking = progress
        self.cancel = cancel
        super.init(frame: .zero)

        let glass = GlassView()
        glass.cornerRadius = 18
        add(glass)
        glass.fill(self)
        body.maximumNumberOfLines = 3
        body.lineBreakMode = .byWordWrapping
        body.preferredMaxLayoutWidth = 320
        body.isHidden = message.isEmpty
        for field in [heading, body] { field.setContentCompressionResistancePriority(.init(740), for: .horizontal) }
        let words = stack(.vertical, 2, [heading, body])
        if progress {
            known.maxValue = 1
            known.isIndeterminate = false
            known.isHidden = true
            for one in [bar, known] {
                one.style = .bar
                one.controlSize = .small
                one.size(240, nil)
                one.setAccessibilityLabel(title)
                words.addArrangedSubview(one)
            }
            bar.isIndeterminate = true
            bar.startAnimation(nil)
            words.setCustomSpacing(6, after: body)
        }
        let row = stack(.horizontal, 12, [picture, words, buttons])
        let inside = NSView()
        inside.add(row)
        activate(row.topAnchor.constraint(equalTo: inside.topAnchor, constant: 10), row.bottomAnchor.constraint(equalTo: inside.bottomAnchor, constant: -10),
                 row.leadingAnchor.constraint(equalTo: inside.leadingAnchor, constant: 16), row.trailingAnchor.constraint(equalTo: inside.trailingAnchor, constant: -10),
                 row.heightAnchor.constraint(greaterThanOrEqualTo: words.heightAnchor))
        glass.show(inside)
        paint(kind)
        if let action { buttons.addArrangedSubview(ActionButton(title: action, image: nil) { [weak self] in handler(); self?.close() }) }
        if kind == .error { addCopy() }
        if !progress {
            addClose()
        } else if cancel != nil {
            buttons.addArrangedSubview(IconButton("xmark", "Cancel", side: 24, points: 10) { [weak self] in
                self?.cancel?()
                self?.close()
            })
        }
        let menu = NSMenu([ActionItem("Copy Message", Icon.copy) { [weak self] in self?.copyWords() }])
        self.menu = menu
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    private func paint(_ kind: Notices.Kind) { picture.contentTintColor = kind == .error ? .systemRed : .controlAccentColor }

    private func addClose() { buttons.addArrangedSubview(IconButton("xmark", "Dismiss", side: 24, points: 10) { [weak self] in self?.close() }) }
    private func addCopy() { buttons.addArrangedSubview(IconButton("doc.on.doc", "Copy message", side: 24, points: 11) { [weak self] in self?.copyWords() }) }

    private func copyWords() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString([heading.stringValue, body.stringValue].filter { !$0.isEmpty }.joined(separator: "\n"), forType: .string)
    }

    fileprivate func announce() {
        NSAccessibility.post(element: NSApp.mainWindow ?? self, notification: .announcementRequested,
                             userInfo: [.announcement: "\(heading.stringValue). \(body.stringValue)", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// How far the work is, from 0 to 1, or null where that cannot be told.
    func update(_ share: Double?, _ message: String? = nil) {
        guard isWorking else { return }
        if let message {
            body.stringValue = message
            body.isHidden = message.isEmpty
        }
        // Two bars, for one that changes its kind goes on moving.
        bar.isHidden = share != nil
        known.isHidden = share == nil
        if let share { known.doubleValue = min(max(share, 0), 1) }
    }

    /// The work is done; it says so for as long as any other message.
    func finish(_ title: String, _ message: String = "", symbol name: String = "checkmark.circle", action: String? = nil, handler: @escaping () -> Void = {}) {
        end()
        Notices.show(title, message, symbol: name, action: action, handler: handler)
    }

    func fail(_ title: String, _ message: String) {
        end()
        Notices.error(title, message)
    }

    private func end() {
        isWorking = false
        cancel = nil
        removeFromSuperview()
    }

    fileprivate func close(after seconds: Double) {
        stay = seconds
        let task = DispatchWorkItem { [weak self] in self?.close() }
        going = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    // It does not go while it is being read.
    override func mouseEntered(with event: NSEvent) { going?.cancel() }
    override func mouseExited(with event: NSEvent) { if stay > 0 { close(after: stay) } }

    func close() {
        going?.cancel()
        guard superview != nil else { return }
        isWorking = false
        Motion.run(0.2, { animator().alphaValue = 0 }, then: { [weak self] in self?.removeFromSuperview() })
    }
}
