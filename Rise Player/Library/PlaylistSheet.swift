import AppKit
import UniformTypeIdentifiers

/// Asks for a playlist's name, picture and description, for a new one or one there is.
final class PlaylistSheet: NSViewController, NSTextFieldDelegate {
    private let paths: [String]
    private let playlist: Playlist?
    private let cover = PictureWell()
    private let name = NSTextField()
    private let words = NSTextView()
    private var done: NSButton!

    init(paths: [String], name: String?) {
        self.paths = paths
        playlist = nil
        super.init(nibName: nil, bundle: nil)
        self.name.stringValue = name ?? ""
    }

    init(editing playlist: Playlist) {
        self.playlist = playlist
        paths = []
        super.init(nibName: nil, bundle: nil)
        name.stringValue = playlist.name
        words.string = playlist.description ?? ""
        cover.path = playlist.coverPath
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let heading = label(playlist == nil ? "New Playlist" : "Playlist Details", 15, .semibold)
        name.placeholderString = "Playlist name"
        name.delegate = self
        name.setAccessibilityLabel("Name")
        name.size(270, nil)
        words.isRichText = false
        words.font = Typeface.font(13)
        words.textContainerInset = NSSize(width: 2, height: 5)
        words.isVerticallyResizable = true
        words.autoresizingMask = [.width]
        words.allowsUndo = true
        words.setAccessibilityLabel("Description")
        let scroll = NSScrollView()
        scroll.documentView = words
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.size(270, 84)
        let fields = stack(.vertical, 6, [label("Name", 11, .medium, .secondaryLabelColor), name, label("Description (optional)", 11, .medium, .secondaryLabelColor), scroll])
        fields.setCustomSpacing(12, after: name)
        cover.size(150, 150)
        let middle = stack(.horizontal, 20, [cover, fields])
        middle.alignment = .top
        let cancel = ActionButton(title: "Cancel", image: nil) { [weak self] in self?.dismiss(nil) }
        cancel.bezelStyle = .push
        cancel.keyEquivalent = "\u{1b}"
        done = ActionButton(title: playlist == nil ? "Create" : "Save", image: nil) { [weak self] in self?.finish() }
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        for button in [cancel, done!] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true }
        let note = label(paths.isEmpty ? "" : "\(Format.count(paths.count, "song")) will be added to it.", 11, .regular, .secondaryLabelColor)
        let bottom = stack(.horizontal, 8, [note, NSView(), cancel, done])
        let column = stack(.vertical, 16, [heading, middle, bottom])
        bottom.widthAnchor.constraint(equalTo: middle.widthAnchor).isActive = true
        view = NSView()
        view.add(column)
        column.fill(view, 20)
        allow()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // The picture comes first, but the name is what has to be typed.
        view.window?.makeFirstResponder(name)
    }

    private var title2: String { name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func allow() { done.isEnabled = !title2.isEmpty }
    func controlTextDidChange(_ obj: Notification) { allow() }

    private func finish() {
        let title = title2, text = words.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        dismiss(nil)
        guard let playlist else {
            return Actions.trying("Couldn’t make the playlist") {
                try Playlists.create(title, description: text.isEmpty ? nil : text, cover: cover.path, paths: paths)
            }
        }
        Self.apply(Details(name: title, words: text.isEmpty ? nil : text, cover: cover.path), over: Details(name: playlist.name, words: playlist.description, cover: playlist.coverPath), to: playlist)
    }

    private struct Details { var name: String; var words: String?; var cover: String? }

    private static func apply(_ new: Details, over old: Details, to playlist: Playlist) {
        let change = { (new: Details, old: Details) in
            Actions.trying("Couldn’t change the playlist") {
                if new.name != old.name { try Playlists.rename(playlist, to: new.name) }
                if new.words != old.words { try Playlists.setDescription(playlist, new.words) }
                if new.cover != old.cover { try Playlists.setCover(playlist, new.cover) }
            }
        }
        change(new, old)
        // The core keeps its own copy of a cover, and the one before is gone by now.
        let back = Details(name: old.name, words: old.words, cover: new.cover), again = Details(name: new.name, words: new.words, cover: new.cover)
        if old.name != new.name || old.words != new.words { Actions.undoable("Edit Playlist", back: { change(back, again) }, again: { change(again, back) }) }
    }
}

/// A place for a picture: click to choose one, or drop one on it.
final class PictureWell: NSView {
    private let cover = CoverView(symbol: "photo.badge.plus")
    private let hint = label("Choose a picture", 11, .regular, .secondaryLabelColor)
    var path: String? { didSet { show() } }

    init() {
        super.init(frame: .zero)
        add(cover, hint)
        cover.fill(self)
        activate(hint.centerXAnchor.constraint(equalTo: centerXAnchor), hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10))
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Choose a picture")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    private func show() {
        cover.image = path.flatMap(NSImage.init(contentsOfFile:))
        hint.isHidden = cover.image != nil
        setAccessibilityLabel(path == nil ? "Choose a picture" : "Change cover")
    }

    private func choose() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Choose"
        panel.beginSheetModal(for: window) { [weak self] answer in if answer == .OK { self?.path = panel.url?.path } }
    }

    private func press() {
        guard path != nil else { return choose() }
        NSMenu([ActionItem("Change Cover…", Icon.picture) { [weak self] in self?.choose() }, ActionItem("Remove Cover", Icon.remove) { [weak self] in self?.path = nil }]).drop(from: self)
    }

    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { press() } }
    override func keyDown(with event: NSEvent) { if [36, 49, 76].contains(event.keyCode) { press() } else { super.keyDown(with: event) } }
    override func accessibilityPerformPress() -> Bool { press(); return true }

    private func picture(_ info: NSDraggingInfo) -> String? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.first?.path
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { picture(sender) == nil ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let picture = picture(sender) else { return false }
        path = picture
        return true
    }
}
