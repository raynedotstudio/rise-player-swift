import AppKit
import Combine

/// Which visualiser draws, in what colours, and the presets the listener has.
@MainActor
final class Visuals: ObservableObject {
    static let shared = Visuals()

    struct Preset: Codable, Equatable { var id, name, path: String }

    /// Those that are part of the core.
    private static let drawn = [("Bars", "Bars"), ("Ambience", "Waves"), ("Plenoptic", "Panoptic")]
    /// Pictures and videos from the streaming services, which are shown and not drawn.
    private static let media = [("ArtistImages", "Artist Photos"), ("SpotifyCanvas", "Spotify Canvas")]
    static let effects = drawn + media
    static func isMedia(_ id: String) -> Bool { media.contains { $0.0 == id } }
    private static let data = Folders.state + "/ExtensionData/risems-ex-visualiser"
    static let shelf: JSON = ["data": data, "cache": Folders.cache + "/visualisers"]
    private static let place: JSON = ["data": data, "program": data]

    @Published private(set) var presets: [Preset] = []
    @Published private(set) var palette: [Int] = []
    private var preset: Preset?
    private var follow: Set<AnyCancellable> = []
    private var song: String?

    private init() {
        // The core keeps the chosen preset in here, but does not make the folder. Without it every choice is lost.
        try? FileManager.default.createDirectory(atPath: Self.data, withIntermediateDirectories: true)
        refresh()
        NotificationCenter.default.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { [weak self] note in
            switch note.object as? String {
            case "Player.VisualiserColourSource", "Player.CustomVisualiserColours", "Player.AccentColour": self?.song = nil; self?.paint()
            case "Player.Visualisation", "Player.VisualiserTweaks": self?.objectWillChange.send()
            default: break
            }
        }.store(in: &follow)
        Player.shared.$now.receive(on: RunLoop.main).sink { [weak self] _ in self?.paint() }.store(in: &follow)
    }

    /// Files may come to the folder at any time.
    func refresh() {
        let found = (try? Core.call("visualiser.presets", Self.place))
        struct Found: Decodable { var presets: [Preset]; var chosen: Preset? }
        guard let found, let read = try? Core.decode(Found.self, found) else { return }
        preset = read.chosen
        if read.presets != presets { presets = read.presets }
    }

    /// The name of an effect, or the file of a preset.
    var chosen: String {
        let effect = Settings.shared.string("Player.Visualisation")
        if effect == "Custom", let preset { return preset.id }
        return Self.effects.contains { $0.0 == effect } ? effect : "Ambience"
    }

    func choose(_ id: String) {
        if Self.effects.contains(where: { $0.0 == id }) {
            Settings.shared.set("Player.Visualisation", id)
        } else if let data = try? Core.call("visualiser.choosePreset", Self.place.merging(["id": id]) { $1 }), let found = try? Core.decode(Preset?.self, data) {
            refresh()
            // What was picked is what shows, also when the choice could not be written down.
            preset = found
            Settings.shared.set("Player.Visualisation", "Custom")
        } else {
            Notices.show("Couldn’t open this visualiser", (id as NSString).deletingPathExtension, symbol: "exclamationmark.triangle")
        }
        objectWillChange.send()
    }

    /// Null when the file is no preset.
    func importPreset(_ file: URL) -> String? {
        let data = try? Core.call("visualiser.importPreset", Self.place.merging(["path": file.path]) { $1 })
        let made = data.flatMap { try? Core.decode(Preset.self, $0) }
        refresh()
        return made?.id
    }

    func remove(_ id: String) {
        if chosen == id { choose("Bars") }
        setTweak(id, nil, nil)
        do { _ = try Core.call("visualiser.shelf.remove", ["shelf": Self.shelf, "id": id]) } catch {
            Notices.show("Couldn’t delete “\(id)”", error.localizedDescription, symbol: "exclamationmark.triangle")
        }
        refresh()
    }

    // MARK: What can be changed about one

    struct Tweak: Decodable { var key: String; var least, most, step, usual: Double }
    struct Tweaks: Decodable { var tweaks: [Tweak]; var values: [String: Double]; var changed: [String: Double] }

    func tweaks(of id: String) -> Tweaks? {
        (try? Core.call("visualiser.tweaks", ["kept": Settings.shared.string("Player.VisualiserTweaks"), "id": id])).flatMap { try? Core.decode(Tweaks.self, $0) }
    }

    /// Without a key everything about it is as usual again.
    func setTweak(_ id: String, _ key: String?, _ value: Double?) {
        let args: JSON = ["kept": Settings.shared.string("Player.VisualiserTweaks"), "id": id, "key": key ?? NSNull(), "value": value.map { Int($0) } ?? NSNull()]
        if let text = (try? Core.call("visualiser.setTweak", args)).flatMap(Core.object) as? String { Settings.shared.set("Player.VisualiserTweaks", text) }
    }

    // MARK: Colours

    private func paint() {
        let source = Settings.shared.string("Player.VisualiserColourSource"), path = Player.shared.now?.path
        guard song != path || song == nil else { return }
        song = path
        switch source {
        case "BuiltIn": palette = []
        case "Custom": palette = colours("textPalette", ["colours": Settings.shared.strings("Player.CustomVisualiserColours")])
        case "SystemAccent":
            // macOS does not tell the core what its accent is, so the palette is made of it here.
            palette = colours("textPalette", ["colours": [NSColor.controlAccentColor.hex, (NSColor.controlAccentColor.highlight(withLevel: 0.4) ?? .white).hex, (NSColor.controlAccentColor.shadow(withLevel: 0.4) ?? .black).hex]])
        default:
            guard let path, !path.contains("://") else { return palette = [] }
            Task {
                let cover = await Artwork.shared.picture(for: path)
                let made = await Task.detached { () -> [Int] in
                    guard let small = cover?.tiffRepresentation else { return [] }
                    let jpeg = NSBitmapImageRep(data: small)?.representation(using: .jpeg, properties: [:]) ?? Data()
                    return (try? Core.call("visualiser.coverPalette", ["cover": jpeg.base64EncodedString()])).flatMap(Core.object) as? [Int] ?? []
                }.value
                if song == path { palette = made }
            }
        }
    }

    private func colours(_ how: String, _ args: JSON) -> [Int] { (try? Core.call("visualiser." + how, args)).flatMap(Core.object) as? [Int] ?? [] }

    /// What the core is to draw now.
    var look: JSON {
        let id = chosen, isPreset = !Self.effects.contains { $0.0 == id }
        return ["effect": isPreset ? "Custom" : id, "preset": isPreset ? preset?.path ?? "" : "", "usePalette": !palette.isEmpty, "palette": palette, "tweaks": tweaks(of: id)?.values ?? [:]]
    }
}
