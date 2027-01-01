import AppKit
import UniformTypeIdentifiers

/// Get Info: what a file is, or what several have alike, and all that can be changed about them.
@MainActor
final class InfoWindow: NSWindowController, NSWindowDelegate {
    private static var open: [InfoWindow] = []
    /// More at once would take long to read, and say little.
    static let most = 2000

    let paths: [String]
    private(set) var sheet: TagSheet
    private let header = InfoHeader()
    private let tabs = NSSegmentedControl()
    private let holder = NSView()
    private let message = label("", 11, .regular, .secondaryLabelColor)
    private var saveButton: NSButton!
    private var revertButton: NSButton!
    private(set) var pages: [InfoTab] = []
    private var isBusy = false
    private var isClosing = false

    static func show(_ paths: [String]) {
        let paths = Array(paths.filter { FileManager.default.fileExists(atPath: $0) }.prefix(most))
        guard !paths.isEmpty else {
            Notices.show("Nothing to show", "The file isn’t there any more, or it is not on this Mac.", symbol: "info.circle")
            return
        }
        if let known = open.first(where: { $0.paths == paths }), let window = known.window { return ToolWindows.show(window, true) }
        let made = InfoWindow(paths)
        open.append(made)
        if open.count == 1 { if made.window?.setFrameUsingName("Information") == false { made.window?.center() } } else if let last = open.dropLast().last?.window, let window = made.window {
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: last.frame.minX + 20, y: last.frame.maxY - 20)))
        }
        ToolWindows.show(made.window!, true)
        made.reload()
    }

    init(_ paths: [String]) {
        self.paths = paths
        sheet = TagSheet(paths: paths, isVideo: paths.allSatisfy(Core.isVideo))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 420)
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenAuxiliary
        super.init(window: window)
        window.delegate = self
        window.title = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count.formatted()) Items"
        if paths.count == 1 { window.representedURL = URL(fileURLWithPath: paths[0]) }
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let view = NSView()
        tabs.segmentStyle = .automatic
        tabs.trackingMode = .selectOne
        tabs.target = self
        tabs.action = #selector(chooseTab)
        tabs.setAccessibilityLabel("Section")
        saveButton = ActionButton(title: "Save", image: nil) { [weak self] in self?.save() }
        saveButton.bezelStyle = .push
        saveButton.keyEquivalent = "s"
        saveButton.keyEquivalentModifierMask = .command
        saveButton.bezelColor = .controlAccentColor
        saveButton.toolTip = "Save changes (⌘S)"
        revertButton = ActionButton(title: "Revert", image: nil) { [weak self] in self?.showSheet() }
        revertButton.bezelStyle = .push
        message.maximumNumberOfLines = 2
        message.lineBreakMode = .byWordWrapping
        let edge = NSBox()
        edge.boxType = .separator
        view.add(header, tabs, holder, edge, message, revertButton, saveButton)
        activate(header.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                 header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
                 tabs.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14), tabs.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                 holder.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8), holder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 holder.trailingAnchor.constraint(equalTo: view.trailingAnchor), holder.bottomAnchor.constraint(equalTo: edge.topAnchor),
                 edge.leadingAnchor.constraint(equalTo: view.leadingAnchor), edge.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 edge.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -12),
                 saveButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20), saveButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
                 revertButton.trailingAnchor.constraint(equalTo: saveButton.leadingAnchor, constant: -10), revertButton.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
                 message.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), message.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
                 message.trailingAnchor.constraint(lessThanOrEqualTo: revertButton.leadingAnchor, constant: -12))
        header.changed = { [weak self] in self?.edited() }
        window?.contentView = view
        edited()
    }

    // MARK: Showing

    func reload(then: @escaping () -> Void = {}) {
        message.stringValue = "Reading…"
        let paths = paths
        Task {
            if let read = try? await away({ TagSheet.read(paths) }) { sheet = read }
            showSheet()
            then()
        }
    }

    private func showSheet() {
        let chosen = tabs.selectedSegment >= 0 && tabs.segmentCount > tabs.selectedSegment ? tabs.label(forSegment: tabs.selectedSegment) : nil
        window?.makeFirstResponder(nil)
        header.show(sheet)
        pages = [DetailsTab(sheet)]
        if sheet.holdsLyrics { pages.append(LyricsTab(sheet)) }
        if paths.count > 1 { pages.append(SongsTab(sheet)) } else { pages.append(MediaTab(sheet)) }
        pages.append(FileTab(sheet))
        tabs.segmentCount = pages.count
        for (index, page) in pages.enumerated() {
            page.changed = { [weak self] in self?.edited() }
            tabs.setLabel(page.title ?? "", forSegment: index)
        }
        tabs.selectedSegment = max(0, pages.firstIndex { $0.title == chosen } ?? 0)
        chooseTab()
        message.stringValue = sheet.canEdit ? "" : "The tags of this file cannot be edited."
        edited()
    }

    func choose(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        tabs.selectedSegment = index
        chooseTab()
    }

    @objc private func chooseTab() {
        guard pages.indices.contains(tabs.selectedSegment) else { return }
        let page = pages[tabs.selectedSegment].view
        guard page.superview !== holder else { return }
        holder.subviews.forEach { $0.removeFromSuperview() }
        holder.add(page)
        page.fill(holder)
    }

    // MARK: Saving

    var change: TagChange {
        var change = TagChange()
        change.artwork = header.newArtwork
        pages.forEach { $0.add(to: &change) }
        return change
    }

    private func edited() {
        let has = sheet.canEdit && !isBusy && !change.isEmpty
        saveButton.isEnabled = has
        revertButton.isEnabled = has
        window?.isDocumentEdited = has
    }

    func save(then: @escaping () -> Void = {}) {
        // What is being typed counts too.
        window?.makeFirstResponder(nil)
        let change = change, paths = paths, isVideo = sheet.isVideo
        guard sheet.canEdit, !change.isEmpty, !isBusy else { return }
        isBusy = true
        edited()
        message.stringValue = "Saving…"
        Task {
            let (copies, problem) = await Writing.to(paths) { (FileCopies(paths), change.write(paths, isVideo: isVideo)) }
            isBusy = false
            if let problem, paths.count == 1 {
                // Nothing was written, so what was typed stays to be tried again.
                edited()
                message.stringValue = ""
                return tell(problem)
            }
            window?.undoManager?.removeAllActions()
            if let copies { offerUndo(UndoStep(copies)) }
            reload {
                if let problem { self.tell(problem) }
                then()
            }
        }
    }

    private func tell(_ problem: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Unable to save the info"
        alert.informativeText = problem
        alert.beginSheetModal(for: window)
    }

    private final class UndoStep {
        var copies: FileCopies?
        init(_ copies: FileCopies? = nil) { self.copies = copies }
    }

    private func offerUndo(_ step: UndoStep) {
        window?.undoManager?.registerUndo(withTarget: self) { target in MainActor.assumeIsolated { target.putBack(step) } }
        window?.undoManager?.setActionName("Save Info")
    }

    private func putBack(_ step: UndoStep) {
        // Asked for while undoing, this becomes what redo does.
        let other = UndoStep()
        offerUndo(other)
        Task {
            guard let copies = step.copies else { return }
            let (now, worked) = await Writing.to(paths) { (FileCopies(copies.paths), (try? copies.putBack()) != nil) }
            other.copies = now
            step.copies = nil
            reload { if !worked { self.tell("The file could not be put back as it was.") } }
        }
    }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sheet.canEdit, !change.isEmpty, !isClosing else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(sender.title)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let lose = alert.addDestructiveButton("Don’t Save")
        lose.keyEquivalent = "d"
        lose.keyEquivalentModifierMask = .command
        alert.beginSheetModal(for: sender) { answer in
            switch answer {
            case .alertFirstButtonReturn: self.save { self.window?.close() }
            case .alertThirdButtonReturn:
                self.isClosing = true
                self.window?.close()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        window?.saveFrame(usingName: "Information")
        window?.undoManager?.removeAllActions()
        Self.open.removeAll { $0 === self }
    }
}

/// The cover, with the name of what it is beside it.
private final class InfoHeader: NSView {
    private let well = CoverWell()
    private let title = label("", 17, .semibold)
    private let subtitle = label("", 13, .regular, .secondaryLabelColor)
    private let facts = label("", 12, .regular, .tertiaryLabelColor)
    private var button: NSButton!
    private var sheet: TagSheet?
    private(set) var newArtwork: Data?
    var changed: () -> Void = {}

    init() {
        super.init(frame: .zero)
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping
        title.cell?.truncatesLastVisibleLine = true
        button = ActionButton(title: "Edit Cover", image: symbol("chevron.down", 9, .semibold)) { [weak self] in
            guard let self else { return }
            menu().drop(from: button)
        }
        button.bezelStyle = .push
        button.imagePosition = .imageTrailing
        let words = stack(.vertical, 3, [title, subtitle, facts, button])
        words.setCustomSpacing(10, after: facts)
        add(well, words)
        well.size(120, 120)
        activate(well.leadingAnchor.constraint(equalTo: leadingAnchor), well.topAnchor.constraint(equalTo: topAnchor), well.bottomAnchor.constraint(equalTo: bottomAnchor),
                 words.leadingAnchor.constraint(equalTo: well.trailingAnchor, constant: 16), words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                 words.centerYAnchor.constraint(equalTo: well.centerYAnchor))
        well.dropped = { [weak self] in self?.set($0) }
        well.makeMenu = { [weak self] in self?.menu() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var artwork: Data? { newArtwork.map { $0.isEmpty ? nil : $0 } ?? sheet?.artwork }

    func show(_ sheet: TagSheet) {
        self.sheet = sheet
        newArtwork = nil
        let text = { (id: String) in sheet.texts[id] ?? "" }
        if sheet.paths.count == 1 {
            title.stringValue = text("title").isEmpty ? sheet.fileName : text("title")
            subtitle.stringValue = [text("artist"), text("album")].filter { !$0.isEmpty }.joined(separator: " – ")
        } else {
            title.stringValue = text("album").isEmpty ? Format.count(sheet.paths.count, "item") : text("album")
            subtitle.stringValue = text("albumArtist").isEmpty ? text("artist") : text("albumArtist")
        }
        subtitle.isHidden = subtitle.stringValue.isEmpty
        let size = sheet.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        facts.stringValue = [sheet.paths.count > 1 ? Format.count(sheet.paths.count, "item") : nil, sheet.kind.isEmpty ? nil : sheet.kind,
                             sheet.durationMs > 0 ? Format.time(sheet.durationMs) : nil, size].compactMap { $0 }.joined(separator: " · ")
        button.isEnabled = sheet.canEdit
        well.isLocked = !sheet.canEdit
        paint()
    }

    private func paint() {
        well.cover.symbol = sheet?.isVideo == true ? "film" : "music.note"
        well.data = artwork
        well.cover.image = artwork.flatMap { Artwork.shrink($0, to: 480) }
        // A video without a picture of its own shows what is in it.
        if artwork == nil, newArtwork == nil, sheet?.isVideo == true, let path = sheet?.paths.first {
            Task {
                let still = await Artwork.shared.picture(for: path)
                if artwork == nil, newArtwork == nil, sheet?.paths.first == path { well.cover.image = still }
            }
        }
        well.setAccessibilityLabel(artwork == nil ? "No cover" : "Cover")
    }

    /// The core writes JPEG, PNG, GIF and BMP. Anything else becomes a JPEG.
    private func set(_ data: Data) {
        let known: [[UInt8]] = [[0xFF, 0xD8], [0x89, 0x50, 0x4E, 0x47], [0x47, 0x49, 0x46], [0x42, 0x4D]]
        if known.contains(where: { data.starts(with: $0) }) {
            newArtwork = data
        } else {
            guard let picture = NSBitmapImageRep(data: data)?.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { return NSSound.beep() }
            newArtwork = picture
        }
        paint()
        changed()
    }

    func menu() -> NSMenu {
        let pasted = NSPasteboard.general
        let picture = pasted.data(forType: .png) ?? pasted.data(forType: .tiff)
        let export = ActionItem("Export…", Icon.export) { [weak self] in self?.export() }
        let copy = ActionItem("Copy", Icon.copy) { [weak self] in
            guard let data = self?.artwork, let image = NSImage(data: data) else { return }
            pasted.clearContents()
            pasted.writeObjects([image])
        }
        let paste = ActionItem("Paste", Icon.paste) { [weak self] in if let picture { self?.set(picture) } }
        let choose = ActionItem("Choose…", Icon.picture) { [weak self] in self?.choose() }
        let remove = ActionItem("Remove", Icon.trash) { [weak self] in
            self?.newArtwork = self?.sheet?.artwork == nil ? nil : Data()
            self?.paint()
            self?.changed()
        }
        let canEdit = sheet?.canEdit == true
        choose.isEnabled = canEdit
        paste.isEnabled = canEdit && picture != nil
        remove.isEnabled = canEdit && artwork != nil
        copy.isEnabled = artwork != nil
        export.isEnabled = artwork != nil
        return NSMenu([choose, paste, .separator(), copy, export, .separator(), remove])
    }

    private func choose() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { [weak self] answer in
            if answer == .OK, let url = panel.url, let data = try? Data(contentsOf: url) { self?.set(data) }
        }
    }

    private func export() {
        guard let window, let data = artwork else { return }
        let panel = NSSavePanel()
        let isPng = data.starts(with: [0x89, 0x50])
        panel.allowedContentTypes = [isPng ? .png : data.starts(with: [0x47, 0x49]) ? .gif : data.starts(with: [0x42, 0x4D]) ? .bmp : .jpeg]
        panel.nameFieldStringValue = "Cover"
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let url = panel.url else { return }
            do { try data.write(to: url) } catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
}

/// A cover that takes a picture dropped on it, and can be dragged elsewhere.
private final class CoverWell: NSView, NSDraggingSource {
    let cover = CoverView()
    var data: Data?
    var isLocked = false
    var dropped: (Data) -> Void = { _ in }
    var makeMenu: () -> NSMenu? = { nil }
    private var isAimed = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        add(cover)
        cover.fill(self)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        focusRingType = .exterior
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = Theme.coverCorners(120) + 3
        layer?.borderWidth = isAimed ? 3 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    private func picture(_ info: NSDraggingInfo) -> Data? {
        let board = info.draggingPasteboard
        if let url = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL])?.first {
            return try? Data(contentsOf: url)
        }
        return board.data(forType: .png) ?? board.data(forType: .tiff)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isLocked, sender.draggingSource as? CoverWell !== self, picture(sender) != nil else { return [] }
        isAimed = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isAimed = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isAimed = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let picture = picture(sender) else { return false }
        dropped(picture)
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let data, let image = NSImage(data: data) else { return }
        let item = NSDraggingItem(pasteboardWriter: image)
        item.setDraggingFrame(bounds, contents: cover.image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

/// One part of the window.
class InfoTab: NSViewController {
    let sheet: TagSheet
    var changed: () -> Void = {}

    init(_ sheet: TagSheet, _ title: String) {
        self.sheet = sheet
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Adds what the listener changed here. Nothing was when it was never opened.
    func add(to change: inout TagChange) {}
}

final class DetailsTab: InfoTab, NSTextFieldDelegate {
    private var fields: [String: NSTextField] = [:]
    private var changes: [String: JSON] = [:]
    private let rating = NSLevelIndicator()

    init(_ sheet: TagSheet) { super.init(sheet, "Details") }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        var groups = sheet.isVideo ? TagField.video : TagField.song
        if sheet.paths.count > 1 {
            // Those that each has for itself are in the list of songs.
            groups = groups.map { $0.filter { !["title", "track"].contains($0.id) } }
        }
        var parts: [NSView] = []
        for (index, group) in groups.enumerated() {
            var rows: [(String, NSView)] = []
            var waiting: (TagField, NSView)?
            for field in group {
                let view = editor(field)
                if field.id == "track" || field.id == "disc" { waiting = (field, view); continue }
                if field.title == "of" {
                    let what = field.id == "trackCount" ? "Track" : "Disc"
                    view.setAccessibilityLabel("\(what) count")
                    fields[field.id]?.setAccessibilityLabel("\(what) count")
                    if let (number, box) = waiting {
                        rows.append((number.title, pair(box, view)))
                        waiting = nil
                    } else { rows.append(("\(what) count", narrow(view))) }
                    continue
                }
                rows.append((field.title, field.isNumber ? narrow(view) : view))
            }
            if index == 0 { rows.append(("Rating", ratingRow())) }
            parts.append(formGrid(rows))
        }
        view = scrollingColumn(parts)
    }

    private func pair(_ first: NSView, _ second: NSView) -> NSView {
        for box in [first, second] { box.widthAnchor.constraint(equalToConstant: 64).isActive = true }
        let row = stack(.horizontal, 8, [first, label("of", 13, .regular, .secondaryLabelColor), second, NSView()])
        row.alignment = .firstBaseline
        return row
    }

    private func narrow(_ view: NSView) -> NSView {
        view.widthAnchor.constraint(equalToConstant: 88).isActive = true
        return stack(.horizontal, 0, [view, NSView()])
    }

    private func ratingRow() -> NSView {
        rating.levelIndicatorStyle = .rating
        rating.minValue = 0
        rating.maxValue = 5
        rating.doubleValue = sheet.rating.rounded()
        rating.isEditable = sheet.canEdit
        rating.placeholderVisibility = .always
        rating.target = self
        rating.action = #selector(rated)
        rating.setAccessibilityLabel("Rating")
        rating.setContentHuggingPriority(.required, for: .horizontal)
        let row = stack(.horizontal, 8, [rating])
        if sheet.mixed.contains("rating") { row.addArrangedSubview(label("Multiple values", 12, .regular, .tertiaryLabelColor)) }
        row.addArrangedSubview(NSView())
        return row
    }

    @objc private func rated() { changed() }

    private func editor(_ field: TagField) -> NSView {
        let box = NSTextField(string: sheet.texts[field.id] ?? "")
        box.identifier = .init(field.id)
        box.delegate = self
        box.isEditable = sheet.canEdit
        box.isSelectable = true
        box.lineBreakMode = .byTruncatingTail
        box.setAccessibilityLabel(field.title)
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fields[field.id] = box
        if TagField.long.contains(field.id) {
            box.usesSingleLineMode = false
            box.lineBreakMode = .byWordWrapping
            box.cell?.wraps = true
            box.cell?.isScrollable = false
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 68).isActive = true
        } else {
            box.usesSingleLineMode = true
        }
        let isMixed = sheet.mixed.contains(field.id)
        if isMixed { box.placeholderString = "Multiple values" }
        guard field.isList || (isMixed && sheet.values[field.id] != nil), sheet.canEdit else { return box }
        weak var place: NSView?
        let button = IconButton("list.bullet", "Show values: \(field.title)", side: 24, points: 11) { [weak self] in
            guard let self, let place else { return }
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = values(field, popover)
            popover.show(relativeTo: place.bounds, of: place, preferredEdge: .maxX)
        }
        place = button
        button.refusesFirstResponder = false
        button.tint = .secondaryLabelColor
        let row = stack(.horizontal, 4, [box, button])
        return row
    }

    /// The separate values of a field, one to a line.
    func values(_ field: TagField, _ popover: NSPopover? = nil) -> ValuesList {
        let box = fields[field.id]!
        if sheet.mixed.contains(field.id), box.stringValue.isEmpty {
            let had = sheet.values[field.id] ?? []
            let rows = had.map { ValuesList.Row(original: $0.text, text: $0.text, count: $0.count, isForAll: false) }
            return ValuesList(field.title, rows, of: sheet.paths.count, canAdd: field.isList) { [weak self] rows in
                guard let self else { return }
                let told = rows.map { row -> JSON in ["original": row.original ?? NSNull(), "text": row.text, "isForAll": row.isForAll] }
                changes[field.id] = askCore("tags.valueChange", ["had": had.map(\.text), "rows": told]) as? JSON
                box.placeholderString = changes[field.id] == nil ? "Multiple values" : "Multiple values, changed"
                changed()
            }
        }
        let rows = TagSheet.parts(box.stringValue, saved: sheet.texts[field.id] ?? "").map { ValuesList.Row(original: $0, text: $0, count: nil, isForAll: true) }
        return ValuesList(field.title, rows, of: 0, canAdd: field.isList) { [weak self] rows in
            box.stringValue = TagSheet.text(of: rows.map(\.text))
            self?.changed()
        }
    }

    func type(_ text: String, in id: String) {
        fields[id]?.stringValue = text
        changed()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let box = obj.object as? NSTextField, let id = box.identifier?.rawValue {
            if TagSheet.numbers.contains(id) {
                let digits = box.stringValue.filter(\.isNumber)
                if digits != box.stringValue { box.stringValue = digits }
            }
            if !box.stringValue.isEmpty { changes[id] = nil }
        }
        changed()
    }

    /// Return makes a new line where there is room for one.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(insertNewline), let id = control.identifier?.rawValue, TagField.long.contains(id) else { return false }
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    override func add(to change: inout TagChange) {
        for (id, box) in fields where box.stringValue != sheet.texts[id] ?? "" { change.texts[id] = box.stringValue }
        change.values = changes.filter { change.texts[$0.key] == nil }
        if isViewLoaded, rating.doubleValue != sheet.rating.rounded() { change.rating = rating.doubleValue }
    }
}

/// The separate values of a field, to change, take away and add to.
final class ValuesList: NSViewController, NSTextFieldDelegate {
    struct Row { var original: String?; var text: String; var count: Int?; var isForAll: Bool }

    private var rows: [Row]
    private let total: Int
    private let canAdd: Bool
    private let told: ([Row]) -> Void
    private let column = stack(.vertical, 6, [])

    init(_ title: String, _ rows: [Row], of total: Int, canAdd: Bool, _ told: @escaping ([Row]) -> Void) {
        self.rows = rows
        self.total = total
        self.canAdd = canAdd
        self.told = told
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = scrollingColumn([label(title ?? "", 13, .semibold), column], spacing: 10, inset: 14)
        view = scroll
        view.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let fits = view.heightAnchor.constraint(equalTo: scroll.documentView!.heightAnchor)
        fits.priority = .init(700)
        activate(fits, view.heightAnchor.constraint(lessThanOrEqualToConstant: 360))
        fill()
    }

    private func fill(focus: Bool = false) {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var last: NSTextField?
        for (index, row) in rows.enumerated() {
            let box = NSTextField(string: row.text)
            box.tag = index
            box.delegate = self
            box.setAccessibilityLabel(title)
            last = box
            let remove = IconButton("minus.circle", "Remove value", side: 24, points: 13) { [weak self] in
                self?.rows.remove(at: index)
                self?.tell(refill: true)
            }
            remove.refusesFirstResponder = false
            remove.tint = .secondaryLabelColor
            let line = stack(.horizontal, 4, [box, remove])
            column.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            if total > 0 {
                let count = row.count.map { $0 == total ? "All files" : "\($0) of \(total) files" } ?? "New"
                let all = CheckButton("Use for all files (\(count))", isOn: row.isForAll) { [weak self] on in
                    self?.rows[index].isForAll = on
                    self?.tell(refill: false)
                }
                all.controlSize = .small
                all.font = Typeface.font(11)
                // Only a list can have more than one, so of the others none is for all but by typing it.
                all.isEnabled = canAdd
                column.addArrangedSubview(all)
                column.setCustomSpacing(12, after: all)
            }
        }
        if rows.isEmpty { column.addArrangedSubview(label("No values", 13, .regular, .secondaryLabelColor)) }
        if canAdd {
            let add = ActionButton(title: "Add a Value", image: symbol("plus", 11)) { [weak self] in
                self?.rows.append(Row(original: nil, text: "", count: nil, isForAll: true))
                self?.fill(focus: true)
            }
            add.bezelStyle = .push
            add.imagePosition = .imageLeading
            column.addArrangedSubview(add)
        }
        if focus, let last { view.window?.makeFirstResponder(last) }
    }

    private func tell(refill: Bool) {
        told(rows)
        if refill { fill() }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let box = obj.object as? NSTextField, rows.indices.contains(box.tag) else { return }
        rows[box.tag].text = box.stringValue
        tell(refill: false)
    }
}

/// A checkbox that runs a closure.
final class CheckButton: NSButton {
    private var handler: (Bool) -> Void = { _ in }

    convenience init(_ title: String, isOn: Bool, handler: @escaping (Bool) -> Void) {
        self.init(checkboxWithTitle: title, target: nil, action: nil)
        self.handler = handler
        state = isOn ? .on : .off
        target = self
        action = #selector(pressed)
    }

    @objc private func pressed() { handler(state == .on) }
}

final class LyricsTab: InfoTab, NSTextViewDelegate {
    private let text = NSTextView()
    private let empty = label("This file doesn’t have embedded lyrics yet.", 13, .regular, .tertiaryLabelColor)

    init(_ sheet: TagSheet) { super.init(sheet, "Lyrics") }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = text
        text.isRichText = false
        text.font = Typeface.font(13)
        text.string = sheet.texts["lyrics"] ?? ""
        text.isEditable = sheet.canEdit
        text.allowsUndo = true
        text.delegate = self
        text.autoresizingMask = .width
        text.isVerticallyResizable = true
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.setAccessibilityLabel("Lyrics")
        let add = ActionButton(title: "Import from File…", image: nil) { [weak self] in self?.importFile() }
        add.bezelStyle = .push
        add.isEnabled = sheet.canEdit
        let find = ActionButton(title: "Find Online", image: nil) {}
        find.bezelStyle = .push
        find.isEnabled = sheet.canEdit && sheet.paths.count == 1 && !(sheet.texts["title"] ?? "").isEmpty && !(sheet.texts["artist"] ?? "").isEmpty
        find.act { [weak self, unowned find] in self?.findOnline(find) }
        let hint = label("Lines may start with their time, such as [00:06.00].", 11, .regular, .secondaryLabelColor)
        view.add(scroll, empty, add, find, hint)
        activate(scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 12), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
                 scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20), scroll.bottomAnchor.constraint(equalTo: add.topAnchor, constant: -10),
                 add.leadingAnchor.constraint(equalTo: scroll.leadingAnchor), add.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
                 find.leadingAnchor.constraint(equalTo: add.trailingAnchor, constant: 8), find.centerYAnchor.constraint(equalTo: add.centerYAnchor),
                 hint.leadingAnchor.constraint(equalTo: find.trailingAnchor, constant: 10), hint.centerYAnchor.constraint(equalTo: add.centerYAnchor),
                 hint.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor),
                 empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor))
        empty.isHidden = !text.string.isEmpty
    }

    func textDidChange(_ notification: Notification) {
        empty.isHidden = !text.string.isEmpty
        changed()
    }

    func set(_ words: String) {
        loadViewIfNeeded()
        guard text.shouldChangeText(in: NSRange(location: 0, length: (text.string as NSString).length), replacementString: words) else { return }
        text.string = words
        text.didChangeText()
    }

    /// They go in the field, and into the file once it is saved.
    private func findOnline(_ button: NSButton) {
        let song: JSON = ["path": sheet.paths[0], "title": sheet.texts["title"] ?? "", "artist": sheet.texts["artist"] ?? "", "album": sheet.texts["album"] ?? "", "seconds": Int(sheet.durationMs / 1000)]
        button.isEnabled = false
        Task {
            var found: LyricsSheet?
            for service in LyricsFinder.Service.allCases where found == nil { found = await LyricsFinder.shared.find(song, from: service) }
            button.isEnabled = true
            if let found { set(found.isTimed ? found.lrc : found.text) } else { Notices.show("No lyrics found", sheet.texts["title"] ?? "", symbol: "quote.bubble") }
        }
    }

    private func importFile() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc"), .plainText].compactMap { $0 }
        panel.prompt = "Import"
        panel.beginSheetModal(for: window) { [weak self] answer in
            var known = String.Encoding.utf8
            if answer == .OK, let url = panel.url, let words = try? String(contentsOf: url, usedEncoding: &known) { self?.set(words) }
        }
    }

    override func add(to change: inout TagChange) {
        if isViewLoaded, text.string != sheet.texts["lyrics"] ?? "" { change.texts["lyrics"] = text.string }
    }
}

/// The songs of an album, by disc: their names and numbers, and their order.
final class SongsTab: InfoTab, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private enum Line: Equatable { case disc(Int), song(Int) }

    private let table = NSTableView()
    private var now: [TagChange.Song]
    private var lines: [Line] = []
    private static let dragged = NSPasteboard.PasteboardType("studio.rayne.rise.info-song")

    init(_ sheet: TagSheet) {
        let text = { (number: Int) in number == 0 ? "" : String(number) }
        now = sheet.songs.map { .init(path: $0.path, isKnown: $0.isKnown, title: $0.title, track: text($0.track), disc: text($0.disc), before: $0) }
        super.init(sheet, sheet.isVideo ? "Videos" : "Songs")
        let discs = Set(sheet.songs.map(\.disc)).sorted()
        for disc in discs {
            if discs.count > 1 { lines.append(.disc(disc)) }
            lines += sheet.songs.indices.filter { sheet.songs[$0].disc == disc }.map { .song($0) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        for (id, title, width) in [("track", "Track", 46.0), ("disc", "Disc", 40), ("title", "Title", 230), ("length", "Length", 60)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = id == "title" ? 120 : width
            column.resizingMask = id == "title" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        table.style = .inset
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.doubleAction = #selector(openOne)
        table.target = self
        if sheet.canEdit, !sheet.isVideo { table.registerForDraggedTypes([Self.dragged]) }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let hint = label(sheet.canEdit && !sheet.isVideo ? "Drag songs to number them anew." : "", 11, .regular, .secondaryLabelColor)
        view = NSView()
        view.add(scroll, hint)
        activate(scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 8), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -8),
                 hint.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), hint.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { if case .disc = lines[row] { true } else { false } }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch lines[row] {
        case .disc(let disc): return label(disc == 0 ? "No disc number" : "Disc \(disc)", 12, .semibold, .secondaryLabelColor)
        case .song(let index):
            guard let id = tableColumn?.identifier.rawValue else { return nil }
            let song = now[index]
            if id == "length" { return centred(label(Format.time(song.before.durationMs), 12, .regular, .secondaryLabelColor)) }
            let box = NSTextField(string: ["track": song.track, "disc": song.disc][id] ?? song.title)
            box.isBordered = false
            box.drawsBackground = false
            box.isEditable = song.isKnown && sheet.canEdit
            box.usesSingleLineMode = true
            box.lineBreakMode = .byTruncatingTail
            box.identifier = .init(id)
            box.tag = index
            box.delegate = self
            box.setAccessibilityLabel("\(tableColumn?.title ?? "") of \(song.title)")
            if id == "title", song.title.isEmpty { box.placeholderString = (song.path as NSString).lastPathComponent }
            if !song.isKnown { box.textColor = .tertiaryLabelColor }
            return centred(box)
        }
    }

    private func centred(_ box: NSTextField) -> NSView {
        let cell = NSView()
        cell.add(box)
        activate(box.leadingAnchor.constraint(equalTo: cell.leadingAnchor), box.trailingAnchor.constraint(equalTo: cell.trailingAnchor), box.centerYAnchor.constraint(equalTo: cell.centerYAnchor))
        return cell
    }

    @objc private func openOne() {
        if lines.indices.contains(table.clickedRow), case .song(let index) = lines[table.clickedRow] { InfoWindow.show([now[index].path]) }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let box = obj.object as? NSTextField, now.indices.contains(box.tag) else { return }
        if box.identifier?.rawValue != "title" { box.stringValue = box.stringValue.filter(\.isNumber) }
        switch box.identifier?.rawValue {
        case "track": now[box.tag].track = box.stringValue
        case "disc": now[box.tag].disc = box.stringValue
        default: now[box.tag].title = box.stringValue
        }
        changed()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard sheet.canEdit, case .song(let index) = lines[row], now[index].isKnown else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.dragged)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        operation == .above && info.draggingSource as? NSTableView === tableView ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let from = info.draggingPasteboard.string(forType: Self.dragged).flatMap(Int.init) else { return false }
        move(from, to: row > from ? row - 1 : row)
        return true
    }

    /// The core knows which numbers the songs get.
    func move(_ from: Int, to: Int) {
        lines.insert(lines.remove(at: from), at: to)
        let told = lines.map { line -> JSON in
            switch line {
            case .disc(let disc): ["disc": disc]
            case .song(let index): ["song": index]
            }
        }
        let songs = now.map { ["disc": Int($0.disc) ?? 0, "track": Int($0.track) ?? 0, "isKnown": $0.isKnown] as JSON }
        for place in askCore("tags.number", ["songs": songs, "lines": told]) as? [JSON] ?? [] {
            guard let index = (place["song"] as? NSNumber)?.intValue, now.indices.contains(index) else { continue }
            if let disc = (place["disc"] as? NSNumber)?.intValue { now[index].disc = disc == 0 ? "" : String(disc) }
            if let track = (place["track"] as? NSNumber)?.intValue { now[index].track = track == 0 ? "" : String(track) }
        }
        table.reloadData()
        changed()
    }

    override func add(to change: inout TagChange) { change.songs = now }
}

/// The streams and chapters of a file, and the subtitles inside a video.
final class MediaTab: InfoTab {
    private struct Embedded { var id: Int; var words: String; var isRemoved = false }
    private struct Added { var path: String; var language: String; var isForced: Bool; var lines: Int }

    private var embedded: [Embedded] = []
    private var added: [Added] = []
    private var canEditSubtitles = false
    private let list = stack(.vertical, 6, [])
    private var isRead = false

    init(_ sheet: TagSheet) { super.init(sheet, "Media") }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let wait = NSProgressIndicator()
        wait.style = .spinning
        wait.controlSize = .small
        wait.startAnimation(nil)
        view.add(wait)
        activate(wait.centerXAnchor.constraint(equalTo: view.centerXAnchor), wait.centerYAnchor.constraint(equalTo: view.centerYAnchor))
        let path = sheet.paths[0], isVideo = sheet.isVideo
        Task {
            let found = try? await away { () -> (JSON?, JSON?) in
                (Engine.libraryPath.flatMap { askCore("media.inspect", ["library": $0, "path": path]) as? JSON },
                 isVideo ? askCore("tracks.subtitles", ["path": path]) as? JSON : nil)
            }
            wait.removeFromSuperview()
            show(found?.0 ?? [:], found?.1)
            isRead = true
        }
    }

    private static func language(_ code: String) -> String { code.isEmpty ? "" : Locale.current.localizedString(forIdentifier: code) ?? code }

    private func show(_ found: JSON, _ subtitles: JSON?) {
        let text = { (from: JSON, name: String) in from[name] as? String ?? "" }
        let number = { (from: JSON, name: String) in (from[name] as? NSNumber)?.doubleValue ?? 0 }
        let rate = { (kbps: Double) in kbps > 0 ? "\(Int(kbps).formatted()) kbps" : "" }
        var parts: [NSView] = []
        func section(_ title: String, _ rows: [(String, String)]) {
            let known = rows.filter { !$0.1.isEmpty }
            guard !known.isEmpty else { return }
            let part = stack(.vertical, 8, [label(title, 13, .semibold)])
            let grid = formGrid(known.map { ($0.0, valueText($0.1)) })
            part.addArrangedSubview(grid)
            grid.widthAnchor.constraint(equalTo: part.widthAnchor).isActive = true
            parts.append(part)
        }
        let length = number(found, "durationMs") > 0 ? Int64(number(found, "durationMs")) : sheet.durationMs
        let total = sheet.bytes.map { length > 0 ? Double($0) * 8 / Double(length) : 0 } ?? 0
        section("General", [("Container", text(found, "container").isEmpty ? sheet.kind : text(found, "container")), ("Duration", length > 0 ? Format.time(length) : ""),
                            ("Total bitrate", rate(total)), ("Projection", number(found, "degrees") > 0 ? "\(Int(number(found, "degrees")))°\(found["is3d"] as? Bool == true ? " 3D" : "")" : ""),
                            ("Recorded", text(found, "created")), ("Encoder", text(found, "encoder"))])
        let all = { (name: String) in found[name] as? [JSON] ?? [] }
        for (index, track) in all("video").enumerated() {
            let size = number(track, "width") > 0 ? "\(Int(number(track, "width"))) × \(Int(number(track, "height")))" : ""
            let levels = ["limited": "Limited", "full": "Full"][text(track, "levels")] ?? ""
            section(all("video").count > 1 ? "Video \(index + 1)" : "Video", [
                ("Title", text(track, "title")), ("Language", Self.language(text(track, "language"))), ("Codec", text(track, "codec")), ("Profile", text(track, "profile")),
                ("Resolution", size), ("Aspect ratio", text(track, "aspect")),
                ("Frame rate", number(track, "framesPerSecond") > 0 ? "\(number(track, "framesPerSecond").formatted(.number.precision(.fractionLength(0 ... 3)))) fps" : ""),
                ("Bitrate", rate(number(track, "kbps"))), ("Bit depth", number(track, "bitDepth") > 0 ? "\(Int(number(track, "bitDepth")))-bit" : ""), ("Chroma", text(track, "chroma")),
                ("Dynamic range", text(track, "range")), ("Peak brightness", number(track, "peak") > 0 ? "\(Int(number(track, "peak"))) nits" : ""),
                ("Colour primaries", text(track, "primaries")), ("Transfer", text(track, "transfer")), ("Matrix", text(track, "matrix")), ("Levels", levels),
                ("Rotation", number(track, "rotation") > 0 ? "\(Int(number(track, "rotation")))°" : "")])
        }
        for (index, track) in all("audio").enumerated() {
            let channels = Int(number(track, "channels"))
            section(all("audio").count > 1 ? "Audio \(index + 1)" : "Audio", [
                ("Title", text(track, "title")), ("Language", Self.language(text(track, "language"))), ("Codec", text(track, "codec")), ("Profile", text(track, "profile")),
                ("Channels", text(track, "layout").isEmpty ? (channels > 0 ? "\(channels)" : "") : text(track, "layout")),
                ("Sample rate", number(track, "sampleRate") > 0 ? "\((number(track, "sampleRate") / 1000).formatted()) kHz" : ""),
                ("Bitrate", rate(number(track, "kbps") > 0 ? number(track, "kbps") : sheet.isVideo ? 0 : Double(sheet.texts["kbps"] ?? "") ?? 0))])
        }
        if sheet.isVideo {
            canEditSubtitles = sheet.canEdit && subtitles?["canEdit"] as? Bool == true
            for track in subtitles?["tracks"] as? [JSON] ?? [] {
                let marks = [track["isForced"] as? Bool == true ? "forced" : nil, track["isForDeaf"] as? Bool == true ? "SDH" : nil].compactMap { $0 }
                let words = [Self.language(text(track, "language")).isEmpty ? "No language" : Self.language(text(track, "language")), text(track, "title"), text(track, "format")] + marks
                embedded.append(Embedded(id: (track["id"] as? NSNumber)?.intValue ?? 0, words: words.filter { !$0.isEmpty }.joined(separator: " · ")))
            }
            parts.append(stack(.vertical, 8, [label("Subtitles", 13, .semibold), list]))
            listSubtitles()
        }
        let chapters = all("chapters")
        if !chapters.isEmpty {
            section("Chapters", chapters.enumerated().map { index, chapter in
                (Format.time(Int64(number(chapter, "startMs"))), text(chapter, "title").isEmpty ? "Chapter \(index + 1)" : text(chapter, "title"))
            })
        }
        let scroll = scrollingColumn(parts)
        view.add(scroll)
        scroll.fill(view)
    }

    private func listSubtitles() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, track) in embedded.enumerated() {
            let words = label(track.words, 13, .regular, track.isRemoved ? .tertiaryLabelColor : .labelColor)
            if track.isRemoved { words.attributedStringValue = NSAttributedString(string: track.words, attributes: [.strikethroughStyle: 1, .foregroundColor: NSColor.tertiaryLabelColor, .font: Typeface.font(13)]) }
            let row = stack(.horizontal, 6, [words])
            if canEditSubtitles {
                let button = IconButton(track.isRemoved ? "arrow.uturn.backward.circle" : "minus.circle", track.isRemoved ? "Keep Subtitles" : "Remove subtitles", side: 24, points: 13) { [weak self] in
                    self?.embedded[index].isRemoved.toggle()
                    self?.listSubtitles()
                    self?.changed()
                }
                button.refusesFirstResponder = false
                row.addArrangedSubview(button)
            }
            list.addArrangedSubview(row)
        }
        for (index, file) in added.enumerated() {
            let languages = NSPopUpButton()
            let codes = askCore("tracks.languages") as? [String] ?? []
            let named = codes.map { ($0, Self.language($0)) }.sorted { $0.1.localizedCompare($1.1) == .orderedAscending }
            languages.menu = NSMenu([ActionItem("No Language") { [weak self] in self?.set(index) { $0.language = "" } }] + named.map { code, name in
                ActionItem(name) { [weak self] in self?.set(index) { $0.language = code } }
            })
            languages.selectItem(at: (named.firstIndex { $0.0 == file.language } ?? -1) + 1)
            languages.setAccessibilityLabel("Language")
            let forced = CheckButton("Forced", isOn: file.isForced) { [weak self] on in self?.set(index) { $0.isForced = on } }
            let remove = IconButton("minus.circle", "Remove subtitles", side: 24, points: 13) { [weak self] in
                self?.added.remove(at: index)
                self?.listSubtitles()
                self?.changed()
            }
            remove.refusesFirstResponder = false
            let name = label((file.path as NSString).lastPathComponent)
            name.lineBreakMode = .byTruncatingMiddle
            list.addArrangedSubview(stack(.horizontal, 6, [name, languages, forced, remove]))
        }
        if embedded.isEmpty, added.isEmpty { list.addArrangedSubview(label("None", 13, .regular, .secondaryLabelColor)) }
        if canEditSubtitles {
            let add = ActionButton(title: "Add Subtitles…", image: nil) { [weak self] in self?.addSubtitles() }
            add.bezelStyle = .push
            list.addArrangedSubview(add)
        } else if sheet.canEdit { list.addArrangedSubview(label("This file format can’t hold subtitles.", 11, .regular, .secondaryLabelColor)) }
    }

    private func set(_ index: Int, _ edit: (inout Added) -> Void) {
        edit(&added[index])
        changed()
    }

    func addSubtitles(_ path: String) -> Bool {
        guard let checked = askCore("tracks.checkSubtitles", ["path": path]) as? JSON, (checked["count"] as? NSNumber)?.intValue ?? 0 > 0 else { return false }
        added.append(Added(path: path, language: checked["language"] as? String ?? "", isForced: checked["isForced"] as? Bool ?? false, lines: (checked["count"] as? NSNumber)?.intValue ?? 0))
        listSubtitles()
        changed()
        return true
    }

    private func addSubtitles() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Core.formats.subtitle.compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .OK else { return }
            let refused = panel.urls.filter { !self.addSubtitles($0.path) }
            guard let first = refused.first else { return }
            panel.orderOut(nil)
            let alert = NSAlert()
            alert.messageText = "\(first.lastPathComponent) has no subtitles in it."
            alert.informativeText = "Choose a file of subtitles, such as .srt or .ass."
            alert.beginSheetModal(for: window)
        }
    }

    override func add(to change: inout TagChange) {
        change.subtitlesToRemove = embedded.filter(\.isRemoved).map(\.id)
        change.subtitlesToAdd = added.map { ["path": $0.path, "language": $0.language, "title": "", "isForced": $0.isForced] }
    }
}

final class FileTab: InfoTab {
    private let created = NSDatePicker()
    private let modified = NSDatePicker()

    init(_ sheet: TagSheet) { super.init(sheet, sheet.paths.count == 1 ? "File" : "Files") }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        var rows: [(String, NSView)] = []
        let one = sheet.paths.count == 1
        if one { rows.append(("Name", valueText(sheet.fileName))) } else { rows.append(("Contains", valueText(Format.count(sheet.paths.count, "file")))) }
        rows.append((one ? "File type" : "File types", valueText(sheet.kind)))
        if let bytes = sheet.bytes { rows.append(("Size", valueText(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))) }
        rows.append(("Location", valueText(sheet.folder.isEmpty ? "Several folders" : (sheet.folder as NSString).abbreviatingWithTildeInPath)))
        for (name, date, picker) in [("Date created", sheet.created, created), ("Date modified", sheet.modified, modified)] {
            guard let date else { continue }
            if one {
                picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
                picker.datePickerStyle = .textFieldAndStepper
                picker.dateValue = date
                picker.isEnabled = sheet.canEdit
                picker.target = self
                picker.action = #selector(dated)
                rows.append((name, stack(.horizontal, 0, [picker, NSView()])))
            } else {
                rows.append((name == "Date created" ? "First created" : "Last modified", valueText(date.formatted(date: .abbreviated, time: .shortened))))
            }
        }
        if one, let app = NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: sheet.paths[0])) {
            let picture = NSImageView(image: NSWorkspace.shared.icon(forFile: app.path))
            picture.size(16, 16)
            rows.append(("Opens with", stack(.horizontal, 6, [picture, label(FileManager.default.displayName(atPath: app.path)), NSView()])))
        }
        let paths = sheet.paths
        let reveal = ActionButton(title: "Show in Finder", image: nil) {
            NSWorkspace.shared.activateFileViewerSelecting(paths.prefix(20).map { URL(fileURLWithPath: $0) })
        }
        reveal.bezelStyle = .push
        view = scrollingColumn([formGrid(rows), stack(.horizontal, 0, [reveal, NSView()])])
    }

    @objc private func dated() { changed() }

    override func add(to change: inout TagChange) {
        guard isViewLoaded, sheet.paths.count == 1 else { return }
        // A picker leaves out what is smaller than a second.
        let moved = { (picker: NSDatePicker, date: Date?) in date.flatMap { abs(picker.dateValue.timeIntervalSince($0)) >= 1 ? picker.dateValue : nil } }
        change.created = moved(created, sheet.created)
        change.modified = moved(modified, sheet.modified)
    }
}
