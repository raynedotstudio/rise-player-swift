import AppKit

/// The Settings window: panes down the side, as in System Settings, with a search over all of them.
@MainActor
enum SettingsWindow {
    static let lastPane = "Settings.LastPane"
    private(set) static var window: NSWindow?
    private static var split: SettingsSplit?

    static func show() { show(nil) }

    static func show(_ pane: SettingsPane?, row: String? = nil) {
        make()
        let last = SettingsPane(rawValue: Settings.shared.string(lastPane)) ?? .general
        if let pane = pane ?? (split?.pane == nil ? last : nil) { split?.show(pane, row: row) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Makes the window without showing it.
    @discardableResult
    static func make() -> NSWindow {
        if let window { return window }
        let split = SettingsSplit()
        self.split = split
        let made = NSWindow(contentViewController: split)
        made.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        made.toolbar = NSToolbar(identifier: "Settings")
        made.toolbar?.allowsUserCustomization = false
        made.toolbarStyle = .unified
        made.isReleasedWhenClosed = false
        made.tabbingMode = .disallowed
        made.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        made.minSize = NSSize(width: 660, height: 440)
        made.setContentSize(NSSize(width: 820, height: 640))
        made.center()
        made.setFrameAutosaveName("Settings")
        window = made
        return made
    }

    /// Where a question about the settings is asked: over their window, or over the one with them at its side.
    static var host: NSWindow? { window?.isVisible == true ? window : RootViewController.current?.view.window ?? window }

    static func open(_ pane: SettingsPane, row: String? = nil) { split?.show(pane, row: row) }
    static func remember(_ pane: SettingsPane) { Settings.shared.set(lastPane, pane.rawValue) }
    static func search(_ text: String) -> [(pane: SettingsPane, title: String)] { split?.find(text) ?? [] }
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

final class SettingsSplit: NSSplitViewController {
    private let side = SettingsSidebar()
    private let holder = NSViewController()
    private(set) var pane: SettingsPane?

    override func viewDidLoad() {
        super.viewDidLoad()
        holder.view = NSView()
        let sidebar = NSSplitViewItem(sidebarWithViewController: side)
        sidebar.canCollapse = false
        sidebar.minimumThickness = 226
        sidebar.maximumThickness = 260
        let main = NSSplitViewItem(viewController: holder)
        main.minimumThickness = 430
        addSplitViewItem(sidebar)
        addSplitViewItem(main)
        side.chosen = { [weak self] pane, row in self?.show(pane, row: row) }
        side.find = { [weak self] in self?.find($0) ?? [] }
    }

    func show(_ pane: SettingsPane, row: String? = nil) {
        _ = view
        if self.pane != pane {
            self.pane = pane
            for old in holder.children {
                old.view.removeFromSuperview()
                old.removeFromParent()
            }
            let form = SettingsForm(pane.groups() + SettingsExtras.groups(pane), footer: SettingsReset.footer(pane))
            holder.addChild(form)
            holder.view.add(form.view)
            form.view.fill(holder.view)
            SettingsWindow.remember(pane)
        }
        side.select(pane)
        view.window?.title = pane.title
        if let row { (holder.children.first as? SettingsForm)?.reveal(row) }
    }

    /// The core finds them from inexact words.
    func find(_ text: String) -> [(pane: SettingsPane, title: String)] {
        let all = SettingsPane.shown.flatMap { pane in
            (pane.groups() + SettingsExtras.groups(pane)).flatMap { group in
                group.rows.filter { !$0.title.isEmpty && $0.isShown() }.map { (pane, $0, group.title) }
            }
        }
        let entries = all.map { pane, row, group in
            ["title": row.title, "details": row.details + " " + row.words, "section": pane.title + " " + group] as JSON
        }
        let found = (try? Core.call("settings.search", ["query": text, "entries": entries, "limit": 30])).flatMap(Core.object) as? [NSNumber] ?? []
        return found.map(\.intValue).filter(all.indices.contains).map { (all[$0].0, all[$0].1.title) }
    }
}

final class SettingsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let field = NSSearchField()
    private let table = NSTableView()
    private let nothing = label("No settings found", 12, .regular, .secondaryLabelColor)
    private var results: [(pane: SettingsPane, title: String)]?
    private var pane: SettingsPane?
    private var isSelecting = false
    private var panes: [SettingsPane] = []
    var chosen: (SettingsPane, String?) -> Void = { _, _ in }
    var find: (String) -> [(pane: SettingsPane, title: String)] = { _ in [] }

    override func loadView() {
        view = NSView()
        field.placeholderString = "Search settings"
        field.setAccessibilityLabel("Search settings")
        field.delegate = self
        field.sendsSearchStringImmediately = true
        table.style = .sourceList
        table.headerView = nil
        table.backgroundColor = .clear
        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Settings")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        nothing.isHidden = true
        view.add(field, scroll, nothing)
        let area = view.safeAreaLayoutGuide
        activate(field.topAnchor.constraint(equalTo: area.topAnchor, constant: 4), field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
                 field.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10), scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
                 scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor), nothing.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                 nothing.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 24))
        panes = SettingsPane.shown
        table.reloadData()
    }

    func select(_ pane: SettingsPane) {
        self.pane = pane
        guard isViewLoaded, results == nil else { return }
        isSelecting = true
        defer { isSelecting = false }
        if panes != SettingsPane.shown {
            panes = SettingsPane.shown
            table.reloadData()
        }
        if let index = panes.firstIndex(of: pane) { table.selectRowIndexes([index], byExtendingSelection: false) } else { table.deselectAll(nil) }
    }

    func search(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        results = text.isEmpty ? nil : find(text)
        nothing.isHidden = results?.isEmpty != true
        isSelecting = true
        table.reloadData()
        isSelecting = false
        if results == nil, let pane { select(pane) }
    }

    func controlTextDidChange(_ obj: Notification) { search(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            view.window?.makeFirstResponder(table)
            if table.selectedRow < 0 { table.selectRowIndexes([0], byExtendingSelection: false) }
            return true
        case #selector(NSResponder.insertNewline(_:)) where results?.isEmpty == false:
            table.selectRowIndexes([0], byExtendingSelection: false)
            return true
        default: return false
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results?.count ?? panes.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { results == nil ? 30 : 40 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let shown = results?[row]
        let of = shown?.pane ?? panes[row]
        let title = label(shown?.title ?? of.title)
        let picture = NSImageView(image: symbol(of.symbol, 14))
        picture.size(20, nil)
        cell.textField = title
        cell.imageView = picture
        var words: NSView = title
        if shown != nil { words = stack(.vertical, 1, [title, label(of.title, 11, .regular, .secondaryLabelColor)]) }
        cell.add(picture, words)
        activate(picture.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), picture.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                 words.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 7), words.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                 words.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSelecting, table.selectedRow >= 0 else { return }
        if let results { chosen(results[table.selectedRow].pane, results[table.selectedRow].title) } else { chosen(panes[table.selectedRow], nil) }
    }
}
