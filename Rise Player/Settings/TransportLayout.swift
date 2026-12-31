import AppKit

/// Which playback buttons there are, where, and in what order. The player draws what `current` says.
@MainActor
struct TransportLayout: Equatable {
    enum Section: String, CaseIterable {
        case left = "Left", center = "Center", right = "Right", overflow = "Overflow"
        var title: String { ["Left": "Left", "Center": "Centre", "Right": "Right"][rawValue] ?? "More Menu" }
    }

    private(set) var sections: [Section: [String]] = [:]
    private(set) var text = ""

    /// Nothing is the core's own, which is the same in every edition of the player.
    private static let usual = ""
    private static let preset = "Player.TransportPreset"
    private static let own = "Player.TransportLayout"

    static let controls: [String: (name: String, symbol: String, when: String)] = [
        "Play": ("Play", "play.fill", ""), "SkipBack": ("Skip back", "gobackward.10", ""), "Previous": ("Previous", "backward.fill", ""),
        "Next": ("Next", "forward.fill", ""), "SkipForward": ("Skip forward", "goforward.30", ""),
        "Chapters": ("Chapters", "list.bullet.rectangle", "Only when there are chapters"), "Time": ("Time", "clock", ""),
        "Volume": ("Audio", "speaker.wave.2", ""), "Quality": ("Quality", "sparkles.tv", "Only for online videos"),
        "Tracks": ("Subtitles", "captions.bubble", "Only for videos"), "Lyrics": ("Lyrics", "quote.bubble", "Only for music"),
        "Queue": ("Queue", "list.bullet", "Only when something is playing"), "Fit": ("Zoom", "arrow.up.left.and.down.right.magnifyingglass", "Only for videos"), "CompactOverlay": ("Pop-out player", "pip.enter", ""),
        "FullScreen": ("Full screen", "arrow.up.left.and.arrow.down.right", ""), "Customise": ("Customise", "slider.horizontal.3", ""),
        "Speed": ("Speed", "gauge.with.needle", ""), "Share": ("Share", "square.and.arrow.up", ""), "Open": ("Open", "plus.rectangle.on.folder", ""),
        "OpenFileLocation": ("Show in Finder", "folder", ""), "Settings": ("Settings", "gearshape", ""),
        "Shuffle": ("Shuffle", "shuffle", ""), "Repeat": ("Repeat", "repeat", ""),
    ]

    init(_ text: String) { read(try? Core.call("settings.parseTransportLayout", ["text": text])) }

    private mutating func read(_ data: Data?) {
        guard let made = data.flatMap(Core.object) as? JSON else { return }
        sections = [.left: made["left"], .center: made["center"], .right: made["right"], .overflow: made["overflow"]].mapValues { $0 as? [String] ?? [] }
        text = made["text"] as? String ?? ""
    }

    static var isCustom: Bool { Settings.shared.string(preset) == "Custom" }
    static var current: TransportLayout { TransportLayout(isCustom ? Settings.shared.string(own) : usual) }

    /// Those that are drawn somewhere else, by another setting: the times beside the seek bar, shuffle and repeat in the queue.
    static var elsewhere: [String] {
        (Settings.shared.bool("Player.TimeOnSeekBar") ? ["Time"] : []) + (Settings.shared.bool("Player.ShuffleRepeatInQueue") ? ["Shuffle", "Repeat"] : [])
    }

    /// The controls to draw in a section.
    func shown(_ section: Section) -> [String] { (sections[section] ?? []).filter { !Self.elsewhere.contains($0) } }

    /// `place` counts the shown controls there, without the one that moves.
    mutating func move(_ control: String, to section: Section, at place: Int) {
        read(try? Core.call("settings.placeTransportControl", ["text": text, "control": control, "section": section.rawValue, "place": place, "hidden": Self.elsewhere]))
    }

    func save() {
        Settings.shared.set(Self.own, text)
        Settings.shared.set(Self.preset, "Custom")
    }

    static func useCustom(_ isOn: Bool) {
        // The listener's own starts from what is there.
        if isOn, Settings.shared.string(own).isEmpty { Settings.shared.set(own, TransportLayout(usual).text) }
        Settings.shared.set(preset, isOn ? "Custom" : "Default")
    }

    typealias State = (preset: String, own: String)
    static var state: State {
        get { (Settings.shared.string(preset), Settings.shared.string(own)) }
        set {
            Settings.shared.set(own, newValue.own)
            Settings.shared.set(preset, newValue.preset)
        }
    }
}
