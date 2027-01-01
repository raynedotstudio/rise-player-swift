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
    private let resync = NSButton(title: "Jump to Current Line", target: nil, action: nil)
    /// Whether the line that is sung is further up than what shows.
    private var isAbove: Bool?
    private var pin: IconButton!, more: IconButton!, style: IconButton!
    private var lines: [LyricsLine] = []
    private var tail: [NSView] = []
    private var active = -2
    /// What the lines were made for, as they are only made again for something else.
    private var made = ""
    private var hasPlace = false
    /// Where the line that is sung stands, just under the heading.
    private static let top: CGFloat = 30
    private let soft = CAGradientLayer()
    private var sized: AnyCancellable?
    private let window = NSView()
    private var link: CADisplayLink?
    private var slow: Timer?
    private var isWatching = false
    /// The listener is looking for something, so the page stays where they put it.
    private var isBrowsing = false { didSet { resync.isHidden = !isBrowsing || lyrics.sheet?.isTimed != true; pointBack() } }
    private var browsing: DispatchWorkItem?
    private var follow: Set<AnyCancellable> = []

    /// Under the small player there are only the lines.
    private let isCompact: Bool

    init(isCompact: Bool = false, close: @escaping () -> Void) {
        self.isCompact = isCompact
        self.close = close
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let heading = label("Lyrics", 18, .semibold)
        style = IconButton("textformat.size", "Customise lyrics", side: 28, points: 13) { [weak self] in self?.customise() }
        more = IconButton("ellipsis", "More", side: 28, points: 13) { [weak self] in if let self { NSMenu.brief(PlaybackMenus.lyricsActions()).drop(from: more) } }
        pin = IconButton("pin", "Pin to the side", side: 28, points: 12) { Settings.shared.set("Player.SidebarPinned", !Settings.shared.bool("Player.SidebarPinned")) }
        let hide = IconButton("xmark", "Close lyrics", side: 28, points: 12) { [weak self] in self?.close() }
        let buttons = stack(.horizontal, 2, [style, more, pin, hide])
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = column
        for button in [again, resync] { button.bezelStyle = .push; button.isHidden = true }
        resync.controlSize = .large
        if #available(macOS 26.0, *) {
            resync.bezelStyle = .glass
            resync.borderShape = .capsule
        }
        resync.imagePosition = .imageLeading
        resync.target = self
        resync.action = #selector(comeBack)
        // Lines come and go at the ends rather than being cut off there.
        window.wantsLayer = true
        soft.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        window.layer?.mask = soft
        window.add(scroll)
        scroll.fill(window)
        scroll.contentView.postsFrameChangedNotifications = true
        sized = NotificationCenter.default.publisher(for: NSView.frameDidChangeNotification, object: scroll.contentView).sink { [weak self] _ in MainActor.assumeIsolated { self?.fit() } }
        view.add(heading, buttons, window, message, again, resync)
        if isCompact { [heading, buttons].forEach { $0.isHidden = true } }
        message.maximumNumberOfLines = 0
        message.lineBreakMode = .byWordWrapping
        message.alignment = .center
        activate(heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 4), heading.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
                 buttons.centerYAnchor.constraint(equalTo: heading.centerYAnchor), buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
                 window.topAnchor.constraint(equalTo: isCompact ? view.topAnchor : heading.bottomAnchor, constant: 6), window.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                 window.trailingAnchor.constraint(equalTo: view.trailingAnchor), window.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                 message.centerXAnchor.constraint(equalTo: view.centerXAnchor), message.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                 message.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
                 again.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12), again.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                 resync.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14), resync.centerXAnchor.constraint(equalTo: view.centerXAnchor))
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scroll.contentView).sink { [weak self] _ in self?.pointBack() }.store(in: &follow)
        NotificationCenter.default.publisher(for: NSScrollView.willStartLiveScrollNotification, object: scroll).sink { [weak self] _ in self?.browse() }.store(in: &follow)
        NotificationCenter.default.publisher(for: NSScrollView.didEndLiveScrollNotification, object: scroll).sink { [weak self] _ in self?.browse() }.store(in: &follow)
        lyrics.$version.receive(on: RunLoop.main).sink { [weak self] _ in self?.show() }.store(in: &follow)
        lyrics.$credits.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.showEnding() }.store(in: &follow)
        lyrics.$isLooking.receive(on: RunLoop.main).sink { [weak self] _ in self?.say() }.store(in: &follow)
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            if note.object as? String == "Player.SidebarPinned" { self?.showPin() }
        }.store(in: &follow)
        showPin()
    }

    private func showPin() {
        let isPinned = Settings.shared.bool("Player.SidebarPinned")
        pin.set(isPinned ? "pin.fill" : "pin", isPinned ? "Unpin from the side" : "Pin to the side")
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
        // A window that is on no screen has no frames, and is still to be right once it is seen.
        slow?.invalidate()
        slow = .scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step(); self?.pace() } }
        slow?.tolerance = 0.03
        pace()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        link?.invalidate()
        link = nil
        slow?.invalidate()
        if isWatching { isWatching = false; lyrics.leave() }
    }

    private var saying: DispatchWorkItem?

    /// Most lyrics are there at once, so it only says that it looks for them when that takes a while.
    private func say() {
        saying?.cancel()
        let hasNone = lyrics.sheet == nil, isLooking = lyrics.isLooking
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let text = isLooking && hasNone ? "Searching for lyrics…" : hasNone ? "No lyrics found." : ""
                if self.message.stringValue != text { Motion.crossfade(self.message) }
                self.message.stringValue = text
                self.again.isHidden = !hasNone || isLooking
            }
        }
        saying = work
        if hasNone { DispatchQueue.main.asyncAfter(deadline: .now() + (isLooking ? 0.5 : 0.15), execute: work) } else { work.perform() }
    }

    private var alignment: NSTextAlignment { ["center": .center, "right": .right][(lyrics.settings["textAlignment"] as? String ?? "").lowercased()] ?? .left }

    private func show() {
        let sheet = lyrics.sheet, settings = lyrics.settings
        let isTimed = sheet?.isTimed ?? false, size = lyrics.number("fontSize") > 0 ? lyrics.number("fontSize") : 24
        let words = settings["wordSync"] as? Bool ?? true, family = settings["fontFamily"] as? String ?? "", weight = settings["fontWeight"] as? String ?? ""
        let song = player.now?.path ?? ""
        let wanted = ["\(song)", sheet.map { "\($0.rows.count) \($0.text) \($0.rows.first?.startMs ?? 0)" } ?? "", "\(size) \(words) \(family) \(weight) \(alignment.rawValue)"].joined(separator: "\n")
        say()
        if wanted == made {
            // The offset, the gaps or how the others look: the lines stay, and so does the listener's place among them.
            active = -2
            arrange()
            return stepNow(animated: false)
        }
        made = wanted
        if view.window != nil { Motion.crossfade(window, seconds: 0.3) }
        lines.forEach { $0.removeFromSuperview() }
        active = -2
        isBrowsing = false
        let font = Self.font(family, weight, isTimed ? size : min(size, 20)), alignment = alignment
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
        hasPlace = false
        showEnding()
        // They open where the song is, without the way there.
        if !isTimed { scrollTo(0) }
        stepNow(animated: false)
    }

    /// The credits come later than the words, which stay as they are.
    private func showEnding() {
        tail.forEach { $0.removeFromSuperview() }
        tail = lyrics.sheet.map { ending($0, alignment) } ?? []
        tail.forEach(column.addSubview)
        arrange()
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
        var y: CGFloat = Self.top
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
        column.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 24, lyrics.sheet?.isTimed == true ? (lines.last?.frame.minY ?? 0) - Self.top + scroll.contentView.bounds.height : 0, scroll.contentView.bounds.height))
    }

    private var laidOut = NSSize.zero

    override func viewDidLayout() {
        super.viewDidLayout()
        fit()
    }

    /// The words are only given their size after the view around them.
    private func fit() {
        let size = scroll.contentView.bounds.size
        guard laidOut != size else { return }
        laidOut = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        soft.frame = window.bounds
        let edge = min(28 / max(window.bounds.height, 1), 0.2)
        soft.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        CATransaction.commit()
        arrange()
        // Lines that broke otherwise are not where they were.
        if !isBrowsing, active >= 0 { go(to: active, animated: false) } else { stepNow(animated: false) }
    }

    // MARK: Following

    /// Every frame counts only while words are sung along. Otherwise the slow one is enough.
    private func pace() {
        let moves = player.isPlaying && lyrics.sheet?.isTimed == true && Motion.isOn
        if link?.isPaused == moves { link?.isPaused = !moves }
    }

    @objc private func step() { stepNow(animated: hasPlace) }

    private func stepNow(animated: Bool) {
        guard lyrics.sheet?.isTimed == true, scroll.contentView.bounds.height > 0, !lines.isEmpty else { return }
        let now = player.clock.now(offset: lyrics.offset)
        let line = Int(now.line)
        if line != active {
            active = line
            let fades = lyrics.settings["fadeInactiveLines"] as? Bool ?? true
            for (index, view) in lines.enumerated() { view.set(index == line ? .sung : index < line ? .past : .coming, away: isBrowsing ? 0 : abs(index - max(line, 0)), fades: fades, animated: animated) }
            if isBrowsing { pointBack() } else { go(to: line, animated: animated) }
            hasPlace = true
        }
        if lines.indices.contains(line) { lines[line].sing(now.position_ms) }
    }

    private func browse() {
        if !isBrowsing {
            isBrowsing = true
            // Whoever looks for a line is to be able to read them all.
            lines.forEach { $0.look(away: 0, animated: true) }
        }
        browsing?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.comeBack() } }
        browsing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    /// The arrow points to where the line is from here.
    private func pointBack() {
        guard isBrowsing else { return }
        let above = !lines.indices.contains(active) || lines[active].frame.minY - Self.top < scroll.contentView.bounds.minY
        guard above != isAbove else { return }
        isAbove = above
        resync.image = NSImage(systemSymbolName: above ? "arrow.up" : "arrow.down", accessibilityDescription: nil)
    }

    @objc private func comeBack() {
        browsing?.cancel()
        isBrowsing = false
        for (index, line) in lines.enumerated() { line.look(away: abs(index - max(active, 0)), animated: true) }
        go(to: active)
    }

    private func go(to line: Int, animated: Bool = true) {
        guard line < 0 || lines.indices.contains(line) else { return }
        let clip = scroll.contentView, height = clip.bounds.height, was = clip.bounds.minY
        let to = line < 0 ? 0 : min(max(lines[line].frame.minY - Self.top, 0), max(column.frame.height - height, 0))
        guard abs(to - was) > 0.5 else { return }
        scrollTo(to)
        guard animated, Motion.isOn, view.window != nil else { return }
        // Far away it goes there at once, as the lines on the way could not be read.
        guard abs(to - was) < height * 1.5 else { return Motion.crossfade(window, seconds: 0.35) }
        flow(from: to - was, line)
    }

    private func scrollTo(_ y: CGFloat) {
        scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The page is there already, and each line comes after it: first the one that is sung, and then the others one after another, like a wave
    /// that goes down through them.
    private func flow(from way: CGFloat, _ line: Int) {
        let seen = scroll.contentView.bounds.insetBy(dx: 0, dy: -abs(way) - 40), now = CACurrentMediaTime()
        for (index, view) in (lines as [NSView] + tail).enumerated() where view.frame.intersects(seen) {
            guard let layer = view.layer else { continue }
            let move = CASpringAnimation(keyPath: "transform.translation.y")
            move.mass = 1
            move.stiffness = 110
            move.damping = 19
            move.fromValue = (view.superview?.isFlipped ?? true) ? way : -way
            move.toValue = 0
            move.isAdditive = true
            move.duration = move.settlingDuration
            move.fillMode = .backwards
            move.beginTime = layer.convertTime(now, from: nil) + Double(min(max(index - line, 0), 9)) * 0.04
            layer.add(move, forKey: nil)
        }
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
    /// How far the words are, each from 0 to 8 so that it is not drawn again for nothing.
    private var sung: [Int] = []
    private var isBright: Bool?
    private var state: State?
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
        wantsLayer = true
        paint(bright: !timed)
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        field.layer?.transform = scale(size)
        CATransaction.commit()
    }

    private var colours: (bright: NSColor, dim: NSColor) {
        (.labelColor, Theme.ink(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.65 : 0.4))
    }

    /// All of it in one colour.
    private func paint(bright: Bool) {
        guard isBright != bright else { return }
        isBright = bright
        sung = []
        field.attributedStringValue = NSAttributedString(string: text, attributes: style.merging([.foregroundColor: bright ? colours.bright : colours.dim]) { $1 })
    }

    func set(_ state: State, away: Int, fades: Bool, animated: Bool) {
        let isBright = state == .sung ? words.isEmpty : !fades
        if animated, self.state != state, self.isBright != isBright { Motion.crossfade(field, seconds: 0.4) }
        self.state = state
        self.fades = fades
        paint(bright: isBright)
        look(away: away, animated: animated)
    }

    private var fades = true
    private var size: CGFloat = 1

    /// The one that is sung is a little larger than the others, and those further away are fainter.
    func look(away: Int, animated: Bool) {
        let level: CGFloat = !fades || state == .sung ? 1 : max(1 - 0.09 * CGFloat(away), 0.4)
        let size: CGFloat = state == nil || state == .sung || !isTimed ? 1 : 0.94
        let moves = animated && Motion.isOn && window != nil
        if alphaValue != level { if moves { Motion.run(0.45, { animator().alphaValue = level }) } else { alphaValue = level } }
        guard self.size != size else { return }
        let was = field.layer?.presentation()?.transform ?? scale(self.size)
        self.size = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        field.layer?.transform = scale(size)
        CATransaction.commit()
        guard moves else { return }
        let grow = CASpringAnimation(keyPath: "transform")
        grow.stiffness = 120
        grow.damping = 17
        grow.fromValue = was
        grow.toValue = scale(size)
        grow.duration = grow.settlingDuration
        field.layer?.add(grow, forKey: "size")
    }

    /// From the side the words start at, which stays where it is.
    private func scale(_ size: CGFloat) -> CATransform3D {
        guard size != 1, let layer = field.layer else { return CATransform3DIdentity }
        let side = (style[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .left
        let x = bounds.width * ((side == .center ? 0.5 : side == .right ? 1 : 0) - layer.anchorPoint.x), y = bounds.height * (0.5 - layer.anchorPoint.y)
        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), size, size, 1), -x, -y, 0)
    }

    /// Each word lights up over the time it is sung, or over a part of it when it is long.
    func sing(_ ms: Double) {
        guard !words.isEmpty else { return }
        let now = words.map { word in Int((Motion.part(ms, word.startMs, word.startMs + min(max(word.endMs - word.startMs, 120), 450)) * 8).rounded()) }
        guard now != sung else { return }
        sung = now
        isBright = nil
        let line = NSMutableAttributedString(), colours = colours
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (index, word) in words.enumerated() {
                let end = word.endsWord && index < words.count - 1 && !word.text.hasSuffix(" ") ? " " : ""
                let colour = now[index] == 0 ? colours.dim : now[index] == 8 ? colours.bright : colours.bright.withAlphaComponent(0.4 + 0.45 * CGFloat(now[index]) / 8)
                line.append(NSAttributedString(string: word.text + end, attributes: style.merging([.foregroundColor: colour]) { $1 }))
            }
        }
        field.attributedStringValue = line
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { pressed() }
    override func accessibilityPerformPress() -> Bool { pressed(); return true }
    override func resetCursorRects() { if isTimed { addCursorRect(bounds, cursor: .pointingHand) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        .brief([ActionItem("Jump to Line", "arrow.right.to.line") { [weak self] in self?.pressed() }.enabled(isTimed), .separator(),
                ActionItem("Copy Line", Icon.copy) { [weak self] in self?.copy() }, ActionItem("Copy All Lyrics", Icon.copy) { SongLyrics.shared.copy() }])
    }
}
