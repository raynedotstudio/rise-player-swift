import AppKit

/// The app's own words, in the font the listener chose. Menus and the Mac's controls keep the system's.
@MainActor
enum Typeface {
    /// What was chosen when the app started. Everything on screen has it, so a new one waits for the next start.
    static let family = Settings.shared.string("App.Font")

    static var needsRestart: Bool { Settings.shared.string("App.Font") != family }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        font(family, size, weight) ?? .systemFont(ofSize: size, weight: weight)
    }

    /// For times and numbers that change where they are. Only the system's font has digits that are all as wide.
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        font(family, size, weight) ?? .monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    /// Null for a family that is not there, such as the blank one.
    static func font(_ family: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSFont? {
        guard !family.isEmpty else { return nil }
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: number(weight), size: size)
    }

    /// The font manager counts weights from 0 to 15, where 5 is regular and 9 bold.
    private static func number(_ weight: NSFont.Weight) -> Int {
        switch weight.rawValue {
        case ..<NSFont.Weight.light.rawValue: 2
        case ..<NSFont.Weight.regular.rawValue: 3
        case ..<NSFont.Weight.medium.rawValue: 5
        case ..<NSFont.Weight.semibold.rawValue: 6
        case ..<NSFont.Weight.bold.rawValue: 8
        case ..<NSFont.Weight.heavy.rawValue: 9
        default: 11
        }
    }
}
