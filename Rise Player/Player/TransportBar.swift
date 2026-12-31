import AppKit
import Combine

/// One of the controls the core knows, and when it is of use.
@MainActor
enum TransportControl: String, CaseIterable {
    case play = "Play", skipBack = "SkipBack", previous = "Previous", next = "Next", skipForward = "SkipForward", chapters = "Chapters", time = "Time"
    case volume = "Volume", quality = "Quality", tracks = "Tracks", lyrics = "Lyrics", queue = "Queue", fit = "Fit", compactOverlay = "CompactOverlay"
    case fullScreen = "FullScreen", customise = "Customise", speed = "Speed", share = "Share", open = "Open", openFileLocation = "OpenFileLocation"
    case settings = "Settings", shuffle = "Shuffle", repeats = "Repeat"

    /// The command behind it, for those that only do one thing.
    var command: String {
        switch self {
        case .play: "playPause"
        case .fit: "zoom"
        case .volume: "mute"
        default: rawValue.prefix(1).lowercased() + rawValue.dropFirst()
        }
    }

    var applies: Bool {
        let player = Player.shared, isVideo = player.now?.isVideo ?? false
        switch self {
        case .chapters: return !player.chapters.isEmpty
        case .time: return !Settings.shared.bool("Player.TimeOnSeekBar")
        case .queue: return player.now != nil
        case .shuffle, .repeats: return !Settings.shared.bool("Player.ShuffleRepeatInQueue")
        case .quality: return PlaybackMenus.quality() != nil
        case .tracks: return isVideo || (player.opened?.features.audio ?? 0) > 1
        case .fit: return isVideo
        case .lyrics: return !isVideo
        case .openFileLocation: return player.now?.path.contains("://") == false
        default: return true
        }
    }

    /// Those that leave first when there is no room. Play, previous and next always stay.
    static let spare: [TransportControl] = [.queue, .lyrics, .tracks, .quality, .chapters, .fit, .compactOverlay, .skipBack, .skipForward, .volume, .time, .fullScreen, .settings, .customise,
                                            .openFileLocation, .open, .share, .speed, .repeats, .shuffle]

    /// What takes its place in a menu.
    func menuItems() -> [NSMenuItem] {
        switch self {
        case .time: [PlaybackMenus.setting("Show Time Left", "Player.TimeRemaining", "clock")]
        case .chapters: [PlaybackMenus.chapters()]
        case .volume: [PlaybackMenus.sound()]
        case .quality: [PlaybackMenus.quality()].compactMap { $0 }
        case .tracks: [PlaybackMenus.audioTracks(), PlaybackMenus.subtitles()]
        case .speed: [PlaybackMenus.speed()]
        case .repeats: [PlaybackMenus.repeats()]
        case .fit: [PlaybackMenus.fit(), PlaybackMenus.shape()]
        case .open: [submenu("Open", "folder", TransportRow.openings())]
        case .customise: [PlaybackMenus.customise()]
        default: [PlaybackMenus.command(command)]
        }
    }
}

/// The buttons of the playback bar, as the listener arranged them.
struct BarLayout {
    var left: [String], center: [String], right: [String], overflow: [String]

    @MainActor static var chosen: BarLayout {
        let layout = TransportLayout.current.sections
        return BarLayout(left: layout[.left] ?? [], center: layout[.center] ?? [], right: layout[.right] ?? [], overflow: layout[.overflow] ?? [])
    }

    @MainActor func controls(_ names: [String]) -> [TransportControl] { names.compactMap(TransportControl.init).filter(\.applies) }
}

/// A button that does something else while it is held, again and again unless once is enough.
class HoldButton: IconButton {
    fileprivate var click: () -> Void
    private let hold: () -> Void
    var middle: (() -> Void)?
    var holdsOnce = false
    private var timer: Timer?
    private var wasHeld = false

    init(_ name: String, _ help: String, side: CGFloat = 34, points: CGFloat = 15, click: @escaping () -> Void, hold: @escaping () -> Void) {
        self.click = click
        self.hold = hold
        super.init(name, help, side: side, points: points) {}
    }

    required init?(coder: NSCoder) { fatalError() }
    override func pressed() { click() }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        highlight(true)
        wasHeld = false
        again(after: 0.45)
    }

    private func again(after seconds: Double) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wasHeld = true
                self.hold()
                if !self.holdsOnce { self.again(after: 0.6) }
            }
        }
    }

    private func finish() {
        timer?.invalidate()
        timer = nil
        highlight(false)
    }

    override func mouseDragged(with event: NSEvent) { if !isInside(event) { finish() } }
    override func mouseUp(with event: NSEvent) {
        let counts = timer != nil && !wasHeld && isInside(event)
        finish()
        if counts { click() }
    }

    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2, isInside(event) { middle?() } }
    private func isInside(_ event: NSEvent) -> Bool { bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func viewWillMove(toWindow window: NSWindow?) { if window == nil { finish() } }
}

/// The volume: a click opens all there is to the sound, and the wheel changes it. Held, or with the middle button, it is muted.
final class VolumeButton: HoldButton {
    init(side: CGFloat, points: CGFloat) {
        super.init("speaker.wave.2.fill", "Audio and devices", side: side, points: points, click: {}, hold: { Player.shared.toggleMute() })
        holdsOnce = true
        middle = { Player.shared.toggleMute() }
        click = { [weak self] in if let self { AudioPanel.show(from: self) } }
    }

    required init?(coder: NSCoder) { fatalError() }
    override func scrollWheel(with event: NSEvent) { VolumeSlider.turn(event) }
}

/// The controls under what plays, laid out as the listener chose.
final class TransportBar: NSView {
    private let times = Times()
    private let row = TransportRow(.full)
    /// Which panel is open beside it.
    var panel: NowPlayingViewController.Panel? { didSet { row.panel = panel } }

    init() {
        super.init(frame: .zero)
        let line = times.line(SeekBar(), spacing: 8)
        add(line, row)
        activate(line.topAnchor.constraint(equalTo: topAnchor), line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24), line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
                 row.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 6), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
                 row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24))
    }

    required init?(coder: NSCoder) { fatalError() }
    func refresh() { row.refresh() }
    func menu(all: Bool) -> NSMenu { row.menu(all: all) }
}
