import AppKit

extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    convenience init?(hex: String) {
        guard hex.hasPrefix("#"), hex.count == 7, let number = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(rgb: number)
    }

    var rgb: Int {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        return Int(round(c.redComponent * 255)) << 16 | Int(round(c.greenComponent * 255)) << 8 | Int(round(c.blueComponent * 255))
    }

    var hex: String { String(format: "#%06X", rgb) }

    /// Black or white, whichever is read more easily on this.
    var ink: NSColor {
        let light = (try? Core.call("colour.isLight", ["colour": rgb])).flatMap(Core.object) as? Bool ?? false
        return light ? .black : .white
    }
}

/// The looks that follow the settings and what is playing.
@MainActor
enum Theme {
    static func apply() {
        switch Settings.shared.string("App.Theme") {
        case "Light": NSApp.appearance = NSAppearance(named: .aqua)
        case "Dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    /// `Adaptive` and `AlbumArt` go by the cover, `System` by the Mac's own accent, and anything else is a colour.
    static var accent: NSColor {
        let chosen = Settings.shared.string("Player.AccentColour")
        switch chosen {
        case "Adaptive", "AlbumArt": return Player.shared.accent ?? .controlAccentColor
        case "System": return .controlAccentColor
        default: return NSColor(hex: chosen) ?? .controlAccentColor
        }
    }

    /// Behind every other row.
    static let rowShade = ink(0.035)

    /// Black on a light page and white on a dark one, this strong. A system colour made fainter stays what it was
    /// where it was made, so it can't be read once the page changes.
    static func ink(_ strength: CGFloat) -> NSColor {
        NSColor(name: nil) { ($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.white : .black).withAlphaComponent(strength) }
    }

    /// The accent as words can have it. That of a pale cover can't be read on a light page, nor a dark one's on a dark.
    static var accentForWords: NSColor {
        let accent = accent
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            guard var c = accent.usingColorSpace(.sRGB) else { return accent }
            func part(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            for _ in 0..<10 {
                let light = 0.2126 * part(c.redComponent) + 0.7152 * part(c.greenComponent) + 0.0722 * part(c.blueComponent)
                // About four and a half to one against the page.
                if isDark ? light > 0.22 : light < 0.18 { break }
                c = c.blended(withFraction: 0.15, of: isDark ? .white : .black)?.usingColorSpace(.sRGB) ?? c
            }
            return c
        }
    }

    /// How strongly the window takes the colour of the page that is open.
    static var glaze: CGFloat { Settings.shared.bool("Hub.WindowGlaze.Enabled") ? CGFloat(Settings.shared.int("Hub.WindowGlaze.Opacity")) / 100 : 0 }

    static func isDark(_ view: NSView) -> Bool { view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// The colours of a page for a cover, or null when the listener has turned that off.
    static func page(_ colour: NSColor?, dark: Bool, setting: String) -> NSColor? {
        let settings = Settings.shared
        guard let colour, settings.bool("Look.Tint"), settings.bool(setting) else { return nil }
        let args: JSON = ["colour": colour.rgb, "lightTheme": !dark, "tone": settings.string("Look.TintColour").lowercased()]
        let answer = (try? Core.call("colour.pageColours", args)).flatMap(Core.object)
        guard let background = (answer as? JSON)?["background"] as? NSNumber else { return nil }
        return NSColor(rgb: background.intValue)
    }

    static func coverCorners(_ side: CGFloat) -> CGFloat {
        let base: CGFloat
        switch Settings.shared.string("Look.CoverCorners") {
        case "Square": base = 0
        case "Round": base = 12
        case "Rounder": base = 20
        default: base = 7
        }
        return side < 60 ? base * 0.6 : base
    }

    static var rowHeight: CGFloat {
        switch Settings.shared.string("Look.RowHeight") {
        case "Compact": return 44
        case "Roomy": return 64
        default: return 54
        }
    }
}

enum Format {
    static func time(_ ms: Int64) -> String {
        let seconds = max(0, ms / 1000)
        let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        func two(_ n: Int64) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return h > 0 ? "\(h):\(two(m)):\(two(s))" : "\(m):\(two(s))"
    }

    static func length(_ ms: Int64) -> String {
        let minutes = Int((Double(ms) / 60000).rounded())
        if minutes < 1 { return "under a minute" }
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    static func count(_ number: Int, _ one: String) -> String { "\(number.formatted()) \(one)\(number == 1 ? "" : "s")" }
}
