import AppKit
import Combine

/// The words of the song, which follow it when they are timed. A click on a line goes there.
final class LyricsPanel: NSViewController {
    private let player = Player.shared
    private let lyrics = SongLyrics.shared
    private let close: () -> Void
    private let scroll = NSScrollView()
    private let column = FlippedView()
    private let message = label("", 13, .regular, .secondaryLabelColor)
    private let again = ActionButton(title: "Search Again", image: nil) { SongLyrics.shared.searchAgain() }
    private let resync = ActionButton(title: "Jump to Current Line", image: symbol("arrow.down.to.line", 12)) {}
    private var pin: IconButton!, more: IconButton!, style: IconButton!
    private var lines: [LyricsLine] = []
    private var tail: [NSView] = []
    private var active = -2
    private var link: CADisplayLink?
    private var isWatching = false
    /// The listener is looking for something, so the page stays where they put it.
    private var isBrowsing = false { didSet { resync.isHidden = !isBrowsing || lyrics.sheet?.isTimed != true } }
    private var browsing: DispatchWorkItem?
    private var follow: Set<AnyCancellable> = []

    init(close: @escaping () -> Void) {
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let heading = label("Lyrics", 18, .semibold)
        style = IconButton("textformat.size", "Customise lyrics", side: 28, points: 13) { [weak self] in self?.customise() }
        more = IconButton("ellipsis", "More", side: 28, points: 13) { [weak self] in if let self { NSMenu(PlaybackMenus.lyricsActions()).drop(from: more) } }
        pin = IconButton("pin", "Pin to the side", side: 28, points: 12) { Settings.shared.set("Player.SidebarPinned", !Settings.shared.bool("Player.SidebarPinned")) }
        let hide = IconButton("xmark", "Close lyrics", side: 28, points: 12) { [weak self] in self?.close() }
        let buttons = stack(.horizontal, 2, [style, more, pin, hide])
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = column
        for button in [again, resync] { button.bezelStyle = .push; button.isHidden = true }
        resync.imagePosition = .imageLeading
        resync.target = self
        resync.action = #selector(comeBack)
        view.add(heading, buttons, scroll, message, again, resync)
        message.maximumNumberOfLines = 0
        message.lineBreakMode = .byWordWrapping
        message.alignment = .center
        activate(heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 4), heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
                 buttons.centerYAnchor.constraint(equalTo: heading.centerYAnchor), buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                 scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 message.centerXAnchor.constraint(equalTo: view.centerXAnchor), message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 message.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
                 again.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12), again.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                 resync.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14), resync.centerXAnchor.constraint(equalTo: view.centerXAnchor))
        NotificationCenter.default.publisher(for: NSScrollView.willStartLiveScrollNotification, object: scroll).sink { [weak self] _ in self?.browse() }.store(in: &follow)
        NotificationCenter.default.publisher(for: NSScrollView.didEndLiveScrollNotification, object: scroll).sink { [weak self] _ in self?.browse() }.store(in: &follow)
        lyrics.$version.receive(on: RunLoop.main).sink { [weak self] _ in self?.show() }.store(in: &follow)
        lyrics.$credits.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.show() }.store(in: &follow)
        lyrics.$isLooking.receive(on: RunLoop.main).sink { [weak self] _ in self?.say() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Player.SidebarPinned" { self?.showPin() }
        }.store(in: &follow)
        showPin()
    }

    private func showPin() {
        let isPinned = Settings.shared.bool("Player.SidebarPinned")
        pin.set(isPinned ? "pin.fill" : "pin", isPinned ? "Unpin" : "Pin to the side")
        pin.isOn = isPinned
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        pin.isHidden = !(parent is PanelHost)
        if !isWatching { isWatching = true; lyrics.watch() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        link?.invalidate()
        link = view.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        link?.invalidate()
        link = nil
        if isWatching { isWatching = false; lyrics.leave() }
    }

    private func say() {
        let hasNone = lyrics.sheet == nil
        message.stringValue = lyrics.isLooking && hasNone ? "Searching for lyrics…" : hasNone ? "No lyrics found." : ""
        again.isHidden = !hasNone || lyrics.isLooking
    }

    private func show() {
        let sheet = lyrics.sheet, settings = lyrics.settings
        lines.forEach { $0.removeFromSuperview() }
        tail.forEach { $0.removeFromSuperview() }
        active = -2
        isBrowsing = false
        let size = lyrics.number("fontSize") > 0 ? lyrics.number("fontSize") : 24
        let words = settings["wordSync"] as? Bool ?? true
        let alignment: NSTextAlignment = ["center": .center, "right": .right][(settings["textAlignment"] as? String ?? "").lowercased()] ?? .left
        let isTimed = sheet?.isTimed ?? false
        let font = Self.font(settings["fontFamily"] as? String ?? "", settings["fontWeight"] as? String ?? "", isTimed ? size : min(size, 20))
        lines = (sheet?.rows ?? []).map { row in
            let line = LyricsLine(row, font: font, alignment: alignment, timed: isTimed, byWord: words)
            line.pressed = { [weak self] in
                guard row.isTimed else { return }
                self?.isBrowsing = false
                Player.shared.seek(to: max(row.startMs - Int64(self?.lyrics.offset ?? 0), 0))
            }
            line.copy = {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.text, forType: .string)
            }
            column.addSubview(line)
            return line
        }
        tail = sheet == nil ? [] : ending(sheet!, alignment)
        tail.forEach(column.addSubview)
        say()
        arrange()
        scroll.contentView.scroll(to: .zero)
    }

    /// Weights as the core names them, from the families of this Mac.
    static func font(_ family: String, _ weight: String, _ size: CGFloat) -> NSFont {
        let known: [(String, NSFont.Weight, Int)] = [("thin", .ultraLight, 2), ("extralight", .thin, 3), ("light", .light, 3), ("regular", .regular, 5), ("normal", .regular, 5), ("medium", .medium, 6),
                                                     ("semibold", .semibold, 8), ("bold", .bold, 9), ("extrabold", .heavy, 10), ("black", .black, 11)]
        let found = known.first { $0.0 == weight.lowercased().replacingOccurrences(of: " ", with: "") } ?? ("semibold", .semibold, 8)
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: found.2, size: size) ?? .systemFont(ofSize: size, weight: found.1)
    }

    /// Who made the song, and where the words are from.
    private func ending(_ sheet: LyricsSheet, _ alignment: NSTextAlignment) -> [NSView] {
        var parts: [NSTextField] = []
        let add = { (text: String, size: CGFloat, weight: NSFont.Weight, colour: NSColor) in
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = Typeface.font(size, weight)
            field.textColor = colour
            field.alignment = alignment
            parts.append(field)
        }
        if let credits = lyrics.credits, lyrics.settings["showCredits"] as? Bool ?? true {
            for (title, people) in [("Performing artists", credits.performers), ("Composition and lyrics", credits.writers), ("Production and engineering", credits.production)] where !people.isEmpty {
                add(title, 12, .semibold, .secondaryLabelColor)
                add(people.map { $0.roles.isEmpty ? $0.name : "\($0.name) – \($0.roles.joined(separator: ", "))" }.joined(separator: "\n"), 13, .regular, .labelColor)
            }
            if credits.fromMusicBrainz { add("Credits from MusicBrainz", 11, .regular, .secondaryLabelColor) }
        }
        if !sheet.credit.sourceName.isEmpty {
            let by = sheet.credit.submitter.map { $0.isEmpty ? "" : " · submitted by \($0)" } ?? ""
            add("Lyrics from \(sheet.credit.sourceName)\(by)", 11, .regular, .secondaryLabelColor)
        }
        return parts
    }

    private func arrange() {
        let width = scroll.contentView.bounds.width
        guard width > 0 else { return }
        let gap = lyrics.number("lineSpacing") * 2, room = width - 40
        var y: CGFloat = 24
        for line in lines {
            let height = line.height(for: room)
            line.frame = NSRect(x: 20, y: y, width: room, height: height)
            y += height + gap
        }
        y += 20
        for (index, view) in tail.enumerated() {
            guard let field = view as? NSTextField else { continue }
            field.preferredMaxLayoutWidth = room
            let height = field.sizeThatFits(NSSize(width: room, height: .greatestFiniteMagnitude)).height
            field.frame = NSRect(x: 20, y: y, width: room, height: height)
            y += height + (index % 2 == 1 ? 16 : 3)
        }
        column.frame = NSRect(x: 0, y: 0, width: width, height: max(y + (lyrics.sheet?.isTimed == true ? scroll.bounds.height / 3 : 24), scroll.contentView.bounds.height))
    }

    private var laidOut = CGFloat(0)

    override func viewDidLayout() {
        super.viewDidLayout()
        guard laidOut != scroll.contentView.bounds.width else { return }
        laidOut = scroll.contentView.bounds.width
        arrange()
    }

    // MARK: Following

    @objc private func step() {
        guard lyrics.sheet?.isTimed == true else { return }
        let now = player.clock.now(offset: lyrics.offset)
        let line = Int(now.line)
        if line != active {
            active = line
            let fades = lyrics.settings["fadeInactiveLines"] as? Bool ?? true
            for (index, view) in lines.enumerated() { view.set(index == line ? .sung : index < line ? .past : .coming, fades: fades) }
            if !isBrowsing { go(to: line) }
        }
        if lines.indices.contains(line) { lines[line].sing(now.position_ms) }
    }

    private func browse() {
        isBrowsing = true
        browsing?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.comeBack() } }
        browsing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    @objc private func comeBack() {
        isBrowsing = false
        go(to: active)
    }

    private func go(to line: Int) {
        guard lines.indices.contains(line) else { return }
        let most = max(column.frame.height - scroll.contentView.bounds.height, 0)
        let to = NSPoint(x: 0, y: min(max(lines[line].frame.midY - scroll.contentView.bounds.height * 0.4, 0), most))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.isOn ? 0.45 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            scroll.contentView.animator().setBoundsOrigin(to)
        } completionHandler: { [scroll] in MainActor.assumeIsolated { scroll.reflectScrolledClipView(scroll.contentView) } }
    }

    private func customise() {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = LyricsStyle()
        popover.show(relativeTo: style.bounds, of: style, preferredEdge: .minY)
    }
}

/// How the lyrics look, and how they keep time.
final class LyricsStyle: NSViewController {
    private var follow: Set<AnyCancellable> = []

    override func loadView() {
        let lyrics = SongLyrics.shared
        view = NSView()
        let text = { (key: String) in lyrics.settings[key] as? String ?? "" }
        let choice = { (name: String, key: String, all: @escaping () -> [(String, String)]) in
            ChoiceButton(name) { all().map { title, value in ActionItem(title, on: text(key).caseInsensitiveCompare(value) == .orderedSame) { lyrics.change([key: value]) } } }
        }
        let family = choice("Font", "fontFamily") { [("System Font", "")] + NSFontManager.shared.availableFontFamilies.map { ($0, $0) } }
        let weight = choice("Weight", "fontWeight") {
            let weights = (try? Core.call("fonts.weights", ["family": text("fontFamily")])).flatMap(Core.object) as? [JSON] ?? []
            let names = weights.compactMap { $0["name"] as? String }
            return (names.isEmpty ? ["Regular", "Medium", "SemiBold", "Bold"] : names).map { ($0, $0) }
        }
        let alignment = choice("Alignment", "textAlignment") { ["Left", "Center", "Right"].map { ($0 == "Center" ? "Centre" : $0, $0) } }
        let size = ClosureSlider("Size", 12 ... 48, lyrics.number("fontSize"), step: 1) { lyrics.change(["fontSize": $0]) }
        let spacing = ClosureSlider("Line spacing", 0 ... 24, lyrics.number("lineSpacing"), step: 1) { lyrics.change(["lineSpacing": $0]) }
        size.size(170, nil)
        let toggles = [("Word-by-word highlight", "wordSync"), ("Fade inactive lines", "fadeInactiveLines"), ("Credits", "showCredits")].map { title, key in
            (title, ClosureSwitch(title, lyrics.settings[key] as? Bool ?? true) { lyrics.change([key: $0]) } as NSView)
        }
        let offset = label("", 12)
        offset.font = Typeface.digits(12, .regular)
        offset.alignment = .center
        offset.size(64, nil)
        let earlier = IconButton("minus", "Lower the offset", side: 26, points: 11) { lyrics.nudge(-50) }, later = IconButton("plus", "Raise the offset", side: 26, points: 11) { lyrics.nudge(50) }
        let reset = ActionButton(title: "Reset", image: nil) { lyrics.nudge(-lyrics.offset) }
        reset.bezelStyle = .push
        reset.controlSize = .small
        let time = stack(.horizontal, 4, [earlier, offset, later, reset])
        let grid = form([("Font", family), ("Weight", weight), ("Size", size), ("Line spacing", spacing), ("Alignment", alignment)] + toggles + [("Timing offset", time)])
        for row in 5 ..< 9 { grid.cell(atColumnIndex: 1, rowIndex: row).xPlacement = .leading }
        family.widthAnchor.constraint(equalToConstant: 170).isActive = true
        let hint = label("Raise the offset if the lyrics run late, lower it if they run early.", 11, .regular, .secondaryLabelColor)
        hint.maximumNumberOfLines = 2
        hint.lineBreakMode = .byWordWrapping
        view.add(grid, hint)
        activate(grid.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), grid.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16), grid.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                 hint.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10), hint.leadingAnchor.constraint(equalTo: grid.leadingAnchor), hint.trailingAnchor.constraint(equalTo: grid.trailingAnchor), hint.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14))
        let show = {
            offset.stringValue = "\(lyrics.offset > 0 ? "+" : "")\(Int(lyrics.offset)) ms"
            weight.refresh()
        }
        lyrics.$version.receive(on: RunLoop.main).sink { _ in show() }.store(in: &follow)
        show()
    }
}

private final class LyricsLine: NSView {
    enum State { case past, sung, coming }

    private let field = NSTextField(wrappingLabelWithString: "")
    private let row: LyricsSheet.Row
    private let words: [LyricsSheet.Word]
    private let style: [NSAttributedString.Key: Any]
    private let isTimed: Bool
    private var sungWords = -1
    var pressed: () -> Void = {}
    var copy: () -> Void = {}

    init(_ row: LyricsSheet.Row, font: NSFont, alignment: NSTextAlignment, timed: Bool, byWord: Bool) {
        self.row = row
        isTimed = timed
        words = byWord ? row.words : []
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        style = [.font: font, .paragraphStyle: paragraph]
        super.init(frame: .zero)
        field.isSelectable = false
        addSubview(field)
        paint(timed ? 0 : .max)
        setAccessibilityElement(true)
        setAccessibilityRole(timed ? .button : .staticText)
        setAccessibilityLabel(row.kind == "interlude" ? "Instrumental" : text)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var text: String { row.kind == "interlude" ? "♪" : row.text }

    func height(for width: CGFloat) -> CGFloat {
        let size = NSAttributedString(string: text, attributes: style).boundingRect(with: NSSize(width: width - 4, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(size.height) + 4
    }

    override func layout() {
        super.layout()
        field.frame = bounds
    }

    /// Colours as many of the words as have been sung.
    private func paint(_ sung: Int) {
        guard sung != sungWords else { return }
        sungWords = sung
        let strong = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let bright = NSColor.labelColor, dim = Theme.ink(strong ? 0.65 : 0.4)
        let line = NSMutableAttributedString()
        if words.isEmpty || sung == .max || sung == 0 {
            line.append(NSAttributedString(string: text, attributes: style.merging([.foregroundColor: sung == 0 ? dim : bright]) { $1 }))
        } else {
            for (index, word) in words.enumerated() {
                let end = word.endsWord && index < words.count - 1 && !word.text.hasSuffix(" ") ? " " : ""
                line.append(NSAttributedString(string: word.text + end, attributes: style.merging([.foregroundColor: index < sung ? bright : dim]) { $1 }))
            }
        }
        field.attributedStringValue = line
    }

    func set(_ state: State, fades: Bool) {
        paint(state == .sung ? (words.isEmpty ? .max : 0) : fades ? 0 : .max)
        alphaValue = state == .past && fades ? 0.75 : 1
    }

    func sing(_ ms: Double) {
        guard !words.isEmpty else { return }
        paint(words.filter { $0.startMs <= ms }.count)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { pressed() }
    override func accessibilityPerformPress() -> Bool { pressed(); return true }
    override func resetCursorRects() { if isTimed { addCursorRect(bounds, cursor: .pointingHand) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        NSMenu([ActionItem("Jump to Line", "arrow.right.to.line") { [weak self] in self?.pressed() }.enabled(isTimed), .separator(),
                ActionItem("Copy Line", "doc.on.doc") { [weak self] in self?.copy() }, ActionItem("Copy All Lyrics") { SongLyrics.shared.copy() }])
    }
}
