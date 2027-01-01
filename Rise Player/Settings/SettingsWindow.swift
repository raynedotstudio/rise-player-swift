import AppKit

/// The Settings window: a tab for each pane across its top, and as tall as the pane that is open.
@MainActor
enum SettingsWindow {
    static let lastPane = "Settings.LastPane"
    private static let width: CGFloat = 680
    private(set) static var window: NSWindow?
    private static var tabs: SettingsTabs?

    static func show() { show(nil) }

    static func show(_ pane: SettingsPane?, row: String? = nil) {
        make()
        if let pane { tabs?.show(pane, row: row) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Makes the window without showing it.
    @discardableResult
    static func make() -> NSWindow {
        if let window { return window }
        let tabs = SettingsTabs()
        self.tabs = tabs
        let made = NSWindow(contentViewController: tabs)
        made.styleMask = [.titled, .closable]
        made.toolbar = tabs.toolbar
        made.toolbarStyle = .preference
        made.isReleasedWhenClosed = false
        made.tabbingMode = .disallowed
        made.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        made.center()
        made.setFrameAutosaveName("Settings")
        window = made
        tabs.fit = { fit($0, animated: made.isVisible) }
        tabs.show(SettingsPane(kept: Settings.shared.string(lastPane)) ?? .general)
        return made
    }

    /// Makes the window as tall as its pane, as far as the screen allows with some room around it. Its top stays where it is.
    private static func fit(_ height: CGFloat, animated: Bool) {
        guard let window else { return }
        let room = (window.screen ?? NSScreen.main)?.visibleFrame
        let most = ((room?.height ?? 900) * 0.88).rounded() - (window.frame.height - window.contentLayoutRect.height)
        let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: min(max(height, 160), most))).size
        var frame = NSRect(x: window.frame.midX - size.width / 2, y: window.frame.maxY - size.height, width: size.width, height: size.height)
        if window.screen != nil, let room { frame.origin.y = max(frame.minY, room.minY) }
        guard frame.integral != window.frame.integral else { return }
        if animated, Motion.isOn { Motion.run(0.2, { window.animator().setFrame(frame, display: true) }) } else { window.setFrame(frame, display: true) }
    }

    /// Where a question about the settings is asked: over their window, or over the one with them at its side.
    static var host: NSWindow? { window?.isVisible == true ? window : RootViewController.current?.view.window ?? window }

    static func open(_ pane: SettingsPane, row: String? = nil) { tabs?.show(pane, row: row) }
    static func remember(_ pane: SettingsPane) { Settings.shared.set(lastPane, pane.rawValue) }
}

/// What other parts of the app put in a pane after its own groups, such as the list of extensions. Made again
/// each time the pane is opened.
@MainActor
enum SettingsExtras {
    private static var makers: [SettingsPane: [() -> [SettingsGroup]]] = [:]

    static func add(to pane: SettingsPane, _ make: @escaping () -> [SettingsGroup]) { makers[pane, default: []].append(make) }
    static func groups(_ pane: SettingsPane) -> [SettingsGroup] { (makers[pane] ?? []).flatMap { $0() } }

    /// For a view that is not made of rows.
    static func add(to pane: SettingsPane, title: String, view: @escaping () -> NSView) {
        add(to: pane) { [SettingsGroup(title, [.wide("") { (view(), {}) }])] }
    }
}

/// What the Settings window has in it: the panes as tabs in the toolbar, and a way back from the pages that open from their rows.
final class SettingsTabs: NSViewController, NSToolbarDelegate, SettingsHost {
    private let holder = NSView()
    private let head = NSView()
    private let heading = label("", 13, .semibold)
    private var back: ActionButton!
    private var form: SettingsForm?
    private(set) var pane: SettingsPane?
    private static let headHeight: CGFloat = 40
    private var headSize: NSLayoutConstraint!
    /// Told how much room the open pane wants.
    var fit: (CGFloat) -> Void = { _ in }

    private(set) lazy var toolbar: NSToolbar = {
        let bar = NSToolbar(identifier: "SettingsTabs")
        bar.allowsUserCustomization = false
        bar.displayMode = .iconAndLabel
        bar.delegate = self
        return bar
    }()

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 480))
        back = ActionButton(title: "", image: symbol("chevron.left", 12, .semibold)) { [weak self] in self?.goBack() }
        back.imagePosition = .imageLeading
        back.bezelStyle = .push
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        head.add(back, heading)
        view.add(head, holder)
        headSize = head.heightAnchor.constraint(equalToConstant: 0)
        activate(head.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), head.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 head.trailingAnchor.constraint(equalTo: view.trailingAnchor), headSize,
                 back.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: 20), back.bottomAnchor.constraint(equalTo: head.bottomAnchor, constant: -4),
                 heading.centerXAnchor.constraint(equalTo: head.centerXAnchor), heading.centerYAnchor.constraint(equalTo: back.centerYAnchor),
                 holder.topAnchor.constraint(equalTo: head.bottomAnchor), holder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 holder.trailingAnchor.constraint(equalTo: view.trailingAnchor), holder.bottomAnchor.constraint(equalTo: view.bottomAnchor))
    }

    // MARK: The tabs

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { SettingsPane.shown.map { .init($0.rawValue) } }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: id.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil)
        item.label = pane.title
        item.target = self
        item.action = #selector(choose)
        return item
    }

    @objc private func choose(_ item: NSToolbarItem) { SettingsPane(rawValue: item.itemIdentifier.rawValue).map { show($0) } }

    func goBack() { if let parent = pane?.parent { show(parent) } }

    /// Escape closes the window, as in other apps.
    override func cancelOperation(_ sender: Any?) { view.window?.performClose(sender) }

    // MARK: The panes

    /// `row` is its title, or that of a group.
    func show(_ pane: SettingsPane, row: String? = nil) {
        _ = view
        let pane = row.map(pane.holding) ?? pane
        if self.pane != pane {
            let old = self.pane
            self.pane = pane
            form?.view.removeFromSuperview()
            form?.removeFromParent()
            let made = SettingsForm(pane.groups() + SettingsExtras.groups(pane), footer: SettingsReset.footer(pane))
            form = made
            addChild(made)
            holder.add(made.view)
            made.view.fill(holder)
            SettingsWindow.remember(pane)
            headSize.constant = pane.parent == nil ? 0 : Self.headHeight
            head.isHidden = pane.parent == nil
            heading.stringValue = pane.title
            back.title = pane.parent?.title ?? ""
            back.setAccessibilityLabel("Back to \(back.title)")
            // It is told in the middle of a layout.
            made.resized = { [weak self] in DispatchQueue.main.async { self?.measure() } }
            measure()
            if old?.parent == pane || pane.parent == old { Motion.slideIn(made.view, by: CGVector(dx: pane.parent == nil ? -24 : 24, dy: 0)) } else { Motion.appear(made.view) }
        }
        toolbar.selectedItemIdentifier = .init((pane.parent ?? pane).rawValue)
        view.window?.title = (pane.parent ?? pane).title
        if let row { form?.reveal(row) }
    }

    private func measure() { if let form { fit(form.height + headSize.constant) } }

    override func viewWillAppear() {
        super.viewWillAppear()
        if let pane { view.window?.title = (pane.parent ?? pane).title }
    }
}

/// Finds settings by what is typed in the Help menu, where macOS looks through the menus as well.
@MainActor
final class SettingsSearch: NSObject, NSUserInterfaceItemSearching {
    static let shared = SettingsSearch()
    private final class Found: NSObject {
        let pane: SettingsPane, title: String
        init(_ pane: SettingsPane, _ title: String) { (self.pane, self.title) = (pane, title) }
    }

    func start() { NSApp.registerUserInterfaceItemSearchHandler(self) }

    /// The core finds them from inexact words.
    static func find(_ text: String) -> [(pane: SettingsPane, title: String)] {
        let all = SettingsPane.allCases.flatMap { pane in
            (pane.groups() + SettingsExtras.groups(pane)).flatMap { group in
                group.rows.filter { !$0.title.isEmpty && $0.isShown() }.map { (pane, $0, group.title) }
            }
        }
        let entries = all.map { pane, row, group in
            ["title": row.title, "details": row.details + " " + row.words, "section": pane.path + " " + group] as JSON
        }
        let found = (try? Core.call("settings.search", ["query": text, "entries": entries, "limit": 30])).flatMap(Core.object) as? [NSNumber] ?? []
        return found.map(\.intValue).filter(all.indices.contains).map { (all[$0].0, all[$0].1.title) }
    }

    nonisolated func searchForItems(withSearch text: String, resultLimit: Int, matchedItemHandler handle: @escaping ([Any]) -> Void) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard text.count > 1 else { return handle([]) }
        // macOS asks from a thread of its own.
        DispatchQueue.main.async { MainActor.assumeIsolated { handle(Self.find(text).prefix(resultLimit).map { Found($0.pane, $0.title) }) } }
    }

    nonisolated func localizedTitles(forItem item: Any) -> [String] {
        guard let found = item as? Found else { return [] }
        return ["Settings", found.title]
    }

    nonisolated func performAction(forItem item: Any) {
        guard let found = item as? Found else { return }
        let (pane, title) = (found.pane, found.title)
        DispatchQueue.main.async { MainActor.assumeIsolated { SettingsWindow.show(pane, row: title) } }
    }
}
