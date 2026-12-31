import AppKit
import Combine

/// The visualisers as cards with a picture of each: those that are built in, those the listener has, and
/// those that can be downloaded.
final class VisualiserPicker: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout, NSSearchFieldDelegate {
    static let window = ToolWindow("Visualisers", size: NSSize(width: 760, height: 580), least: NSSize(width: 480, height: 360)) { VisualiserPicker() }
    static func show() { window.show() }

    struct Online: Decodable { var category, fileName, url, author, title: String }

    struct Card: Hashable {
        var id, title, author: String
        /// What the core is asked for a picture of.
        var kind: String
        var url = ""

        var subject: JSON {
            switch kind {
            case "effect": ["kind": "effect", "effect": id]
            case "preset": ["kind": "preset", "id": id]
            default: ["kind": "online", "url": url, "fileName": id]
            }
        }
    }

    private let grid = NSCollectionView()
    private let search = NSSearchField()
    private var category = ""
    private let count = label("", 11, .regular, .secondaryLabelColor)
    private var catalogue: [Online] = []
    private var body = Data()
    private var order: [Int] = []
    private var sections: [(title: String, cards: [Card])] = [("Built In", []), ("Downloaded", []), ("Available to Download", [])]
    private var busy: Set<String> = []
    private var follow: Set<AnyCancellable> = []
    private var waiting: DispatchWorkItem?

    override func loadView() {
        view = NSView()
        search.placeholderString = "Search by name or artist"
        search.delegate = self
        search.setAccessibilityLabel("Search visualisers")
        let categories = (try? Core.call("visualiser.categories")).flatMap(Core.object) as? [String] ?? []
        let kinds = ChoiceButton("Category") { [weak self] in
            ([""] + categories).map { name in ActionItem(name.isEmpty ? "Everything" : name, on: self?.category == name) { self?.category = name; self?.find() } }
        }
        let shuffle = IconButton("shuffle", "Shuffle", side: 28, points: 13) { [weak self] in self?.order.shuffle(); self?.find() }
        let add = ActionButton(title: "Import AVS or MILK…", image: nil) { [weak self] in self?.importFile() }
        add.bezelStyle = .push
        let head = stack(.horizontal, 8, [search, kinds, shuffle, NSView(), count, add])
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        count.setContentCompressionResistancePriority(.init(100), for: .horizontal)

        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 10
        layout.sectionInset = NSEdgeInsets(top: 4, left: 16, bottom: 14, right: 16)
        layout.headerReferenceSize = NSSize(width: 0, height: 30)
        grid.collectionViewLayout = layout
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.delegate = self
        grid.register(VisualiserCard.self, forItemWithIdentifier: VisualiserCard.id)
        grid.register(HeadingView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: HeadingView.id)
        grid.setAccessibilityLabel("Visualisers")
        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let credit = label("Made by their authors and shared through projectM (MilkDrop) and avs4unity (Winamp AVS) on GitHub.", 11, .regular, .secondaryLabelColor)
        view.add(head, scroll, credit)
        activate(head.topAnchor.constraint(equalTo: view.topAnchor, constant: 12), head.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), head.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                 scroll.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 8), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 scroll.bottomAnchor.constraint(equalTo: credit.topAnchor, constant: -6), credit.leadingAnchor.constraint(equalTo: head.leadingAnchor), credit.trailingAnchor.constraint(lessThanOrEqualTo: head.trailingAnchor),
                 credit.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8))

        Visuals.shared.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.sync() }.store(in: &follow)
        Player.shared.$accent.receive(on: RunLoop.main).sink { [weak self] _ in self?.showChosen() }.store(in: &follow)
        sync()
        Task { [weak self] in
            let read = await Task.detached { () -> (Data, [Online]) in
                let body = Bundle.main.url(forResource: "visualisers", withExtension: "txt").flatMap { try? Data(contentsOf: $0) } ?? Data()
                return (body, (try? Core.decode([Online].self, Core.call("visualiser.catalogue", body: body))) ?? [])
            }.value
            guard let self else { return }
            (body, catalogue) = read
            order = catalogue.indices.shuffled()
            find()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        Visuals.shared.refresh()
        sync()
    }

    // MARK: What there is

    private static func name(_ file: String) -> (author: String, title: String) {
        let name = (try? Core.call("visualiser.nameOf", ["file": file])).flatMap(Core.object) as? JSON
        return (name?["author"] as? String ?? "", name?["title"] as? String ?? file)
    }

    private func sync() {
        let effects = Visuals.effects.map { Card(id: $0.0, title: $0.1, author: "", kind: "effect") }
        let ids = (try? Core.call("visualiser.shelf.newestFirst", ["shelf": Visuals.shelf, "ids": Visuals.shared.presets.map(\.id)])).flatMap(Core.object) as? [String]
        let presets = (ids ?? []).map { id -> Card in
            let name = Self.name(id)
            return Card(id: id, title: name.title, author: name.author, kind: "preset")
        }
        if sections[0].cards != effects || sections[1].cards != presets {
            sections[0].cards = effects
            sections[1].cards = presets
            grid.reloadData()
            if !catalogue.isEmpty { find() }
        }
        showChosen()
    }

    private func find() {
        let args: JSON = ["category": category, "text": search.stringValue, "here": Visuals.shared.presets.map(\.id)]
        let body = body, order = order
        Task { [weak self] in
            let wanted = await Task.detached { Set((try? Core.call("visualiser.find", args, body: body)).flatMap(Core.object) as? [Int] ?? []) }.value
            guard let self else { return }
            let cards = order.filter(wanted.contains).map { at -> Card in
                let one = self.catalogue[at]
                return Card(id: one.fileName, title: one.title, author: one.author, kind: "online", url: one.url)
            }
            sections[2].cards = cards
            count.stringValue = cards.isEmpty ? "Nothing found" : "\(cards.count.formatted()) to download"
            grid.reloadData()
            showChosen()
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        waiting?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.find() } }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func showChosen() {
        for case let item as VisualiserCard in grid.visibleItems() { item.show(chosen: isChosen(item.card), busy: busy.contains(item.card?.id ?? "")) }
    }

    private func isChosen(_ card: Card?) -> Bool { card.map { $0.kind != "online" && $0.id == Visuals.shared.chosen } ?? false }

    // MARK: Choosing

    private func pick(_ card: Card) {
        guard card.kind == "online" else { return use(card.id) }
        guard busy.insert(card.id).inserted else { return }
        showChosen()
        Task { [weak self] in
            let done = await LyricsFinder.shared.ask("visualiser.install", ["shelf": Visuals.shelf, "url": card.url, "fileName": card.id])
            self?.busy.remove(card.id)
            Visuals.shared.refresh()
            guard done != nil, Visuals.shared.presets.contains(where: { $0.id == card.id }) else {
                self?.showChosen()
                return Notices.show("“\(card.title)” couldn’t be downloaded", "Check your connection and try again.", symbol: "exclamationmark.triangle")
            }
            self?.use(card.id)
        }
    }

    private func use(_ id: String) {
        Visuals.shared.choose(id)
        Hearing.want()
        if Player.shared.now?.isVideo == false { Settings.shared.set("Player.VisualiserMode", true) }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "Choose MilkDrop presets (.milk) or Winamp AVS presets (.avs)."
        panel.prompt = "Import"
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard answer == .OK else { return }
                var last: String?
                for url in panel.urls {
                    if let id = Visuals.shared.importPreset(url) { last = id } else { Notices.show("This isn’t a visualiser", url.lastPathComponent, symbol: "exclamationmark.triangle") }
                }
                if let last { self?.use(last) }
            }
        }
    }

    private func delete(_ card: Card) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(card.title)”?"
        alert.informativeText = "The file goes to the Trash."
        alert.addDestructiveButton("Delete")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertFirstButtonReturn { MainActor.assumeIsolated { Visuals.shared.remove(card.id) } }
        }
    }

    private func menu(for card: Card) -> NSMenu {
        if card.kind == "online" { return NSMenu([ActionItem("Download", "arrow.down.circle") { [weak self] in self?.pick(card) }]) }
        var items: [NSMenuItem] = [ActionItem("Use", "checkmark", on: isChosen(card)) { [weak self] in self?.use(card.id) },
                                   ActionItem("Settings…", "slider.horizontal.3") { [weak self] in self?.tweak(card) }]
        if card.kind == "preset" { items += [.separator(), ActionItem("Delete…", "trash") { [weak self] in self?.delete(card) }] }
        return NSMenu(items)
    }

    private func tweak(_ card: Card) {
        guard let item = grid.visibleItems().compactMap({ $0 as? VisualiserCard }).first(where: { $0.card == card }) else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = TweaksPanel(card.id, card.title)
        popover.show(relativeTo: item.view.bounds, of: item.view, preferredEdge: .maxY)
    }

    // MARK: The grid

    func numberOfSections(in collectionView: NSCollectionView) -> Int { sections.count }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { sections[section].cards.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: VisualiserCard.id, for: indexPath)
        if let item = item as? VisualiserCard {
            let card = sections[indexPath.section].cards[indexPath.item]
            item.show(card)
            item.show(chosen: isChosen(card), busy: busy.contains(card.id))
            item.makeMenu = { [weak self] in self?.menu(for: card) }
            item.press = { [weak self] in self?.pick(card) }
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> NSView {
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: HeadingView.id, for: indexPath)
        let section = sections[indexPath.section]
        (view as? HeadingView)?.show(section.title, section.cards.isEmpty && indexPath.section == 1 ? "Nothing here yet. Pick one below, or import an AVS or MILK file." : "")
        return view
    }

    func collectionView(_ collectionView: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
        let room = collectionView.bounds.width - 32
        let columns = max(2, (room / 170).rounded(.down))
        let width = ((room - (columns - 1) * 10) / columns).rounded(.down)
        return NSSize(width: width, height: (width * 9 / 16).rounded() + 40)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        grid.collectionViewLayout?.invalidateLayout()
    }

    // MARK: Pictures

    /// Drawn by the core once, and kept. One that is not here yet is fetched to be drawn.
    static func picture(of card: Card) async -> NSImage? {
        let args: JSON = ["shelf": Visuals.shelf, "of": card.subject]
        let kept = await Task.detached { (try? Core.call("visualiser.shelf.picture", args)).flatMap(Core.object) as? String }.value
        var file = kept
        if file == nil { file = await LyricsFinder.shared.ask("visualiser.picture", args).flatMap(Core.object) as? String }
        guard let path = file else { return nil }
        return await Task.detached { (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { Artwork.shrink($0, to: 480) } }.value
    }

    private final class HeadingView: NSView, NSCollectionViewElement {
        static let id = NSUserInterfaceItemIdentifier("heading")
        private let title = label("", 13, .semibold), hint = label("", 12, .regular, .secondaryLabelColor)

        override init(frame: NSRect) {
            super.init(frame: frame)
            let line = stack(.horizontal, 10, [title, hint])
            line.alignment = .firstBaseline
            add(line)
            activate(line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16), line.centerYAnchor.constraint(equalTo: centerYAnchor), line.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16))
        }

        required init?(coder: NSCoder) { fatalError() }
        func show(_ text: String, _ more: String) { title.stringValue = text; hint.stringValue = more }
    }
}

private final class VisualiserCard: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("card")
    private let picture = CoverView(symbol: "waveform")
    private let name = label("", 12, .medium)
    private let author = label("", 11, .regular, .secondaryLabelColor)
    private let mark = NSImageView(image: symbol("checkmark.circle.fill", 16, .semibold))
    private let wheel = NSProgressIndicator()
    private var loading: Task<Void, Never>?
    private(set) var card: VisualiserPicker.Card?
    var makeMenu: () -> NSMenu? = { nil }
    var press: () -> Void = {}

    override func loadView() {
        view = CardView(self)
        picture.corners = 8
        wheel.style = .spinning
        wheel.controlSize = .small
        wheel.isDisplayedWhenStopped = false
        let names = stack(.vertical, 0, [name, author])
        view.add(picture, names, mark, wheel)
        activate(picture.topAnchor.constraint(equalTo: view.topAnchor), picture.leadingAnchor.constraint(equalTo: view.leadingAnchor), picture.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                 picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: 9 / 16), names.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 5),
                 names.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2), names.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
                 mark.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -6), mark.topAnchor.constraint(equalTo: picture.topAnchor, constant: 6),
                 wheel.centerXAnchor.constraint(equalTo: picture.centerXAnchor), wheel.centerYAnchor.constraint(equalTo: picture.centerYAnchor))
    }

    func show(_ card: VisualiserPicker.Card) {
        guard card != self.card else { return }
        self.card = card
        name.stringValue = card.title
        author.stringValue = card.author
        author.isHidden = card.author.isEmpty
        view.toolTip = [card.title, card.author].filter { !$0.isEmpty }.joined(separator: "\n")
        picture.image = nil
        picture.symbol = card.id == "ArtistImages" ? "music.microphone" : card.id == "SpotifyCanvas" ? "play.rectangle" : "waveform"
        loading?.cancel()
        // What comes from the services is another for every song.
        guard !Visuals.isMedia(card.id) else { return }
        loading = Task { [weak self] in
            // Those that are only scrolled past are not worth a download.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let image = await VisualiserPicker.picture(of: card)
            guard !Task.isCancelled, self?.card == card else { return }
            self?.picture.image = image
        }
    }

    func show(chosen: Bool, busy: Bool) {
        mark.isHidden = !chosen
        mark.contentTintColor = Theme.accent
        busy ? wheel.startAnimation(nil) : wheel.stopAnimation(nil)
        view.setAccessibilityLabel([card?.title ?? "", card?.author ?? "", busy ? "Downloading" : chosen ? "In use" : card?.kind == "online" ? "Not downloaded" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        card = nil
    }

    private final class CardView: NSView {
        private weak var item: VisualiserCard?

        init(_ item: VisualiserCard) {
            self.item = item
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { fatalError() }
        override var acceptsFirstResponder: Bool { true }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
        override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { item?.press() } }
        override func mouseDown(with event: NSEvent) {}
        override func keyDown(with event: NSEvent) { ["\r", " "].contains(event.characters) ? item?.press() : super.keyDown(with: event) }
        override func menu(for event: NSEvent) -> NSMenu? { item?.makeMenu() }
        override func accessibilityPerformPress() -> Bool { item?.press(); return true }
    }
}

/// What can be changed about one visualiser, which shows at once.
private final class TweaksPanel: NSViewController {
    private let id: String
    private static let names = ["sensitivity": ("Sensitivity", "How strongly it reacts to the music"), "speed": ("Speed", "How fast it moves"), "brightness": ("Brightness", "Turn it down if it’s too bright"),
                                "zoom": ("Zoom", "Pull the picture in or push it out"), "turn": ("Spin", "Turn the picture left or right"), "warp": ("Ripple", "How much the picture bends"),
                                "detail": ("Detail", "Higher is sharper, but uses more power")]

    init(_ id: String, _ title: String) {
        self.id = id
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let heading = label("\(title ?? "") settings", 13, .semibold)
        var sliders: [(NSSlider, Double)] = []
        let rows = (Visuals.shared.tweaks(of: id).map { all in
            all.tweaks.map { tweak -> (String, NSView) in
                let (name, hint) = Self.names[tweak.key] ?? (tweak.key, "")
                let slider = ClosureSlider(name, tweak.least ... tweak.most, all.values[tweak.key] ?? tweak.usual, step: tweak.step) { [id] in Visuals.shared.setTweak(id, tweak.key, $0) }
                slider.toolTip = hint
                slider.size(170, nil)
                sliders.append((slider, tweak.usual))
                return (name, slider)
            }
        }) ?? []
        let reset = ActionButton(title: "Reset", image: nil) { [id] in
            Visuals.shared.setTweak(id, nil, nil)
            for (slider, usual) in sliders { slider.doubleValue = usual }
        }
        reset.bezelStyle = .push
        let column = stack(.vertical, 12, [heading, form(rows), reset])
        view.add(column)
        column.fill(view, 16)
        heading.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
    }
}
