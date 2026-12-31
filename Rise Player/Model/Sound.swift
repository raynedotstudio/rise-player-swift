import AppKit
import Combine

/// How it sounds: the equaliser, pitch, and how far sound is ahead of the picture.
@MainActor
final class Sound: ObservableObject {
    static let shared = Sound()
    static let bands = ["62", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    static let profiles = [("Flat", "Flat"), ("BassBoost", "Bass Boost"), ("Vocal", "Vocal Clarity"), ("TrebleBoost", "Treble Boost"), ("NightMode", "Night Mode"), ("Cinema", "Cinema")]
    /// The profile of bands the listener set themselves.
    static let own = "Custom"
    static let loudest = 12.0
    private static let kept = "equaliser"

    /// `Off`, one of the profiles, or the listener's own.
    @Published private(set) var profile = "Off"
    @Published private(set) var gains = [Double](repeating: 0, count: 9)
    @Published private(set) var keepsPitch = true
    private var filter = ""
    private var saving: DispatchWorkItem?
    /// What to go back to when it is turned on again.
    private var lastProfile = "Flat"

    private static var file: String { Folders.state + "/equaliser.json" }
    private struct Kept: Codable {
        var Enabled = true
        var Profile: String?
        var Target: String?
        var Bands: [Double]?
        var Revision: Int64 = 0
    }

    var isOn: Bool { profile != "Off" }

    private init() { read() }

    private func read() {
        let kept = FileManager.default.contents(atPath: Self.file).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        profile = kept.map { $0.Enabled ? $0.Profile ?? "Flat" : "Off" } ?? "Off"
        if let bands = kept?.Bands, bands.count == gains.count { gains = bands.map { min(max($0, -Self.loudest), Self.loudest) } }
        if isOn { lastProfile = profile }
        let answer = (try? Core.call("equaliser.read", ["path": Self.file])).flatMap(Core.object) as? JSON
        filter = isOn ? answer?["filter"] as? String ?? "" : ""
    }

    /// A new player sounds as the listener chose.
    func began() {
        apply()
        keepsPitch = Player.shared.engine?.readings(video: false)?.keepsPitch ?? true
    }

    private func apply() {
        guard let engine = Player.shared.engine, engine.call("get", ["name": "af"]) as? String != filter else { return }
        engine.call("set", ["name": "af", "value": filter])
    }

    func choose(_ profile: String) {
        saving?.cancel()
        if profile == Self.own {
            // The file only has one set of bands, so the listener's own are kept beside it.
            let kept = Settings.shared.view(Self.kept)?.split(separator: ",").compactMap { Double($0) } ?? []
            if kept.count == gains.count { gains = kept }
            return write(Self.own)
        }
        _ = try? Core.call("equaliser.choose", ["path": Self.file, "profile": profile])
        read()
        apply()
    }

    func setOn(_ on: Bool) {
        if !on { lastProfile = profile == "Off" ? lastProfile : profile }
        // The listener's own bands are still there after it was off.
        if on ? lastProfile == Self.own : profile == Self.own { return write(on ? Self.own : "Off") }
        choose(on ? lastProfile : "Off")
    }

    func setBand(_ band: Int, _ gain: Double) {
        gains[band] = min(max(gain, -Self.loudest), Self.loudest)
        profile = Self.own
        lastProfile = Self.own
        // A slider that is dragged asks many times a second, and each new filter costs a moment of sound.
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Settings.shared.keep(view: Self.kept, self.gains.map { "\($0)" }.joined(separator: ","))
                self.write(Self.own)
            }
        }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func write(_ profile: String) {
        // Ticks of 100 ns since the year 1, which is what the equaliser app of Windows counts in.
        let ticks = 621_355_968_000_000_000 + Int64(Date().timeIntervalSince1970 * 10_000_000)
        let kept = Kept(Enabled: profile != "Off", Profile: profile, Target: "RiseMediaPlayer", Bands: gains, Revision: ticks)
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: URL(fileURLWithPath: Self.file), options: .atomic) }
        read()
        apply()
    }

    func togglePitch() {
        guard let engine = Player.shared.engine else { return }
        keepsPitch = engine.call("togglePitch") as? Bool ?? keepsPitch
    }

    // MARK: Ahead or behind

    enum Kind: String { case audio, subtitles }

    func delay(of kind: Kind) -> Double { (Player.shared.engine?.call("delay", ["of": kind.rawValue]) as? NSNumber)?.doubleValue ?? 0 }

    func setDelay(of kind: Kind, _ seconds: Double) {
        Player.shared.engine?.call("setDelay", ["of": kind.rawValue, "seconds": (seconds * 1000).rounded() / 1000])
        objectWillChange.send()
    }

    func nudgeDelay(of kind: Kind, by seconds: Double) { setDelay(of: kind, delay(of: kind) + seconds) }
}
