import AppKit

/// Who the listener is, at the foot of the sidebar. It opens the accounts of the streaming services.
final class ProfileButton: NSButton, NSPopoverDelegate {
    override var toolTip: String? { didSet { Tips.watch(self) } }

    private var seen: Any?
    private(set) var popover: NSPopover?
    var isNarrow = false
    /// Of its picture, and of its symbol where there are no colours.
    var side: CGFloat = 20, points: CGFloat = 14

    init() {
        super.init(frame: .zero)
        isBordered = false
        imageHugsTitle = true
        font = Typeface.font(13)
        lineBreakMode = .byTruncatingTail
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        target = self
        action = #selector(open)
        seen = NotificationCenter.default.addObserver(forName: .accountsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dress() }
        }
        dress()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { seen.map(NotificationCenter.default.removeObserver) }

    /// The name and picture, once a service has said them.
    func dress() {
        let service = StreamingAccounts.shown
        let name = service.flatMap { StreamingAccounts.profiles[$0]?.name }
        title = " " + (name ?? "Profile")
        let face = service.flatMap { StreamingAccounts.pictures[$0] }?.copy() as? NSImage
        face?.size = NSSize(width: side, height: side)
        image = face ?? Self.centred(Settings.shared.bool("Hub.ColourfulIcons") ? SidebarIcon.image("profile", side: side) : symbol("person.crop.circle", points), side)
        imagePosition = isNarrow ? .imageOnly : .imageLeading
        toolTip = name.map { "Profile, \($0)" } ?? "Profile"
        setAccessibilityLabel(toolTip)
    }

    /// As wide as a face, so that the words stay where they are.
    static func centred(_ icon: NSImage?, _ side: CGFloat) -> NSImage? {
        guard let icon else { return nil }
        let made = NSImage(size: NSSize(width: side, height: side), flipped: false) { room in
            icon.draw(in: NSRect(x: (room.width - icon.size.width) / 2, y: (room.height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height))
            return true
        }
        made.isTemplate = icon.isTemplate
        return made
    }

    @objc func open() {
        if let popover {
            self.popover = nil
            return popover.close()
        }
        let made = NSPopover()
        made.behavior = .transient
        made.delegate = self
        made.contentViewController = ProfileController { [weak made] in made?.close() }
        popover = made
        made.show(relativeTo: bounds, of: self, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) { if notification.object as? NSPopover === popover { popover = nil } }
}

/// Who is signed in to each service, with a way in and out.
final class ProfileController: NSViewController {
    private let leave: () -> Void

    init(leave: @escaping () -> Void) {
        self.leave = leave
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let accounts = AccountsView(inset: 14, showsPeople: true)
        accounts.leave = leave
        view.add(accounts)
        accounts.fill(view, 4)
        view.widthAnchor.constraint(equalToConstant: 350).isActive = true
    }
}
