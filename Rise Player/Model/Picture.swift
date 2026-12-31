import AppKit
import Combine

/// How a video looks. mpv has no graphics card to draw with here, so what it would do there is done by
/// its filters instead.
@MainActor
final class Picture: ObservableObject {
    static let shared = Picture()

    enum Adjustment: String, CaseIterable {
        case brightness, contrast, saturation, gamma, hue

        var title: String { rawValue.capitalized }
    }

    static let shapes: [(title: String, value: String)] = [("Automatic", "-1"), ("16:9", "16:9"), ("4:3", "4:3"), ("21:9", "21:9"), ("1.85:1", "1.85"), ("1:1", "1")]

    /// Each from -1 to 1, and 0 as the video is.
    @Published private(set) var adjustments: [Adjustment: Double] = [:]
    @Published private(set) var isAdjusting = true
    @Published private(set) var deinterlaces = false
    @Published private(set) var debands = false
    /// Quarters of a turn to the right.
    @Published private(set) var turns = 0
    @Published private(set) var shape = "-1"
    @Published private(set) var stretches = false
    /// Where the part starts and ends that is played again and again.
    @Published private(set) var loop: (from: Double, to: Double?)?
    private var filters = ""
    private var path: String?
    private var waitsForSize = false
    private var lastSize = NSSize.zero
    private var isFirst = false

    var isVideo: Bool { Player.shared.now?.isVideo ?? false }
    var fills: Bool { Settings.shared.bool("Player.Video.Fill") }
    private var engine: Engine? { Player.shared.engine }

    func adjust(_ what: Adjustment, _ value: Double) {
        adjustments[what] = abs(value) < 0.005 ? nil : min(max(value, -1), 1)
        apply()
    }

    func setAdjusting(_ on: Bool) { isAdjusting = on; apply() }
    func setDeinterlaces(_ on: Bool) { deinterlaces = on; apply() }
    func setDebands(_ on: Bool) { debands = on; apply() }
    func rotate() { turns = (turns + 1) % 4; apply() }

    func reset() {
        adjustments = [:]
        isAdjusting = true
        deinterlaces = false
        debands = false
        turns = 0
        apply()
        setShape("-1")
    }

    var isChanged: Bool { !adjustments.isEmpty || deinterlaces || debands || turns != 0 || shape != "-1" }

    private func apply() {
        var parts: [String] = []
        if deinterlaces { parts.append("yadif") }
        if isAdjusting {
            let value = { (what: Adjustment) in self.adjustments[what] ?? 0 }
            var eq: [String] = []
            if value(.brightness) != 0 { eq.append(String(format: "brightness=%.3f", value(.brightness) * 0.5)) }
            if value(.contrast) != 0 { eq.append(String(format: "contrast=%.3f", 1 + value(.contrast) * 0.9)) }
            if value(.saturation) != 0 { eq.append(String(format: "saturation=%.3f", 1 + value(.saturation))) }
            if value(.gamma) != 0 { eq.append(String(format: "gamma=%.3f", pow(4, value(.gamma)))) }
            if !eq.isEmpty { parts.append("eq=" + eq.joined(separator: ":")) }
            if value(.hue) != 0 { parts.append(String(format: "hue=h=%.1f", value(.hue) * 180)) }
        }
        if debands { parts.append("deband") }
        parts += [[], ["transpose=1"], ["hflip", "vflip"], ["transpose=2"]][turns]
        let wanted = parts.isEmpty ? "" : "lavfi=[" + parts.joined(separator: ",") + "]"
        guard wanted != filters else { return }
        filters = wanted
        engine?.call("set", ["name": "vf", "value": wanted])
    }

    // MARK: Shape and size

    func setShape(_ value: String) {
        shape = value
        engine?.call("set", ["name": "video-aspect-override", "value": value])
    }

    /// One the listener typed: `2.39`, `2.39:1` or `16:9`.
    func setShape(typed text: String) -> Bool {
        let parts = text.split(whereSeparator: { ":x/×".contains($0) }).map { Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }
        guard parts.count <= 2, let across = parts.first ?? nil, let up = parts.count == 2 ? parts[1] : 1, across > 0, up > 0, (0.1 ... 10).contains(across / up) else { return false }
        setShape(String(format: "%.4f", across / up))
        return true
    }

    func setFit(fills: Bool) { stretches = false; Settings.shared.set("Player.Video.Fill", fills); applyFit() }
    func setStretches() { stretches = true; applyFit() }

    func applyFit() {
        engine?.call("setFit", ["fit": LookAround.shared.isOn || stretches ? "stretch" : fills ? "fill" : "fit"])
    }

    // MARK: Moments

    func stepFrame(forward: Bool) {
        engine?.call("command", ["words": [forward ? "frame-step" : "frame-back-step"]])
    }

    /// The first time says where the part starts, the second where it ends, and the third forgets it.
    func markLoop() {
        guard let engine else { return }
        let had = loop
        engine.call("command", ["words": ["ab-loop"]])
        readLoop()
        if loop == nil { goOn(after: had) }
    }

    func clearLoop() {
        let had = loop
        engine?.call("clearLoop")
        readLoop()
        goOn(after: had)
    }

    /// mpv takes the end of the part for the end of the file once it has got there, and would stop
    /// instead of playing on. Going to where it already is makes it look again.
    private func goOn(after loop: (Double, Double?)?) {
        guard loop?.1 != nil, let engine, engine.call("get", ["name": "eof-reached"]) as? String == "yes" else { return }
        Player.shared.seek(to: engine.state.position_ms)
    }

    private func readLoop() {
        let at = { (name: String) in (self.engine?.call("get", ["name": name]) as? String).flatMap(Double.init) }
        loop = at("ab-loop-a").map { ($0, at("ab-loop-b")) }
    }

    /// Another one in tests, which must not touch what the listener copied.
    static var pasteboard = NSPasteboard.general

    func copyPicture() {
        let file = NSTemporaryDirectory() + "rise-\(UUID().uuidString).png"
        guard engine?.call("savePicture", ["file": file]) as? Bool == true, let image = NSImage(contentsOfFile: file) else {
            return Notices.show("Couldn’t take a snapshot", "There is no picture yet.", symbol: "exclamationmark.triangle")
        }
        try? FileManager.default.removeItem(atPath: file)
        Self.pasteboard.clearContents()
        Self.pasteboard.writeObjects([image])
        Notices.show("Snapshot copied", "", symbol: "camera")
    }

    // MARK: What plays

    func began(_ item: NowPlaying, isFirst: Bool) {
        guard item.path != path else { return }
        path = item.path
        loop = nil
        engine?.call("clearLoop")
        if abs(Sound.shared.delay(of: .subtitles)) > 0.0005 { Sound.shared.setDelay(of: .subtitles, 0) }
        // The look is for the video it was made for.
        if isChanged { reset() }
        LookAround.shared.began(item)
        waitsForSize = item.isVideo
        self.isFirst = isFirst
        if item.isVideo { sized(Player.shared.videoSize) }
    }

    /// Makes the window as large as the video, if the listener wants that.
    func sized(_ video: NSSize, isSure: Bool = false) {
        guard waitsForSize, video.width > 0, isVideo, let window = RootViewController.current?.view.window, let screen = window.screen ?? .main else { return }
        // mpv still tells the size of the video before until the first picture of this one is there.
        if video == lastSize, !isSure {
            let path = path
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                if let self, self.path == path { sized(Player.shared.videoSize, isSure: true) }
            }
            return
        }
        lastSize = video
        waitsForSize = false
        guard !window.styleMask.contains(.fullScreen), !PopOut.shared.isShown else { return }
        let scale = window.backingScaleFactor
        let size = { (size: NSSize) -> JSON in ["width": Int((size.width * scale).rounded()), "height": Int((size.height * scale).rounded())] }
        let args: JSON = ["when": Settings.shared.string("Player.Video.AutoResize"), "isFirst": isFirst, "video": ["width": Int(video.width), "height": Int(video.height)],
                          "room": size(screen.visibleFrame.size), "frame": ["width": 0, "height": 0]]
        guard let to = (try? Core.call("window.sizeForVideo", args)).flatMap(Core.object) as? JSON,
              let width = (to["width"] as? NSNumber)?.doubleValue, let height = (to["height"] as? NSNumber)?.doubleValue else { return }
        let new = NSSize(width: max(width / scale, window.minSize.width), height: max(height / scale, window.minSize.height))
        let room = screen.visibleFrame
        var frame = NSRect(x: window.frame.midX - new.width / 2, y: window.frame.midY - new.height / 2, width: new.width, height: new.height)
        frame.origin.x = min(max(frame.minX, room.minX), max(room.maxX - frame.width, room.minX))
        frame.origin.y = min(max(frame.minY, room.minY), max(room.maxY - frame.height, room.minY))
        window.setFrame(frame, display: true, animate: window.isVisible && Motion.isOn)
    }
}
