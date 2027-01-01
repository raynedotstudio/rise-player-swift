import AppKit

/// What Finder’s right-click menu can ask for, under Services. Info.plist lists them, and macOS lets the listener
/// turn each of them off.
@MainActor
final class FinderServices: NSObject {
    static let shared = FinderServices()

    static func start() { NSApp.servicesProvider = shared }

    private func files(_ board: NSPasteboard) -> [String] {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.map(\.path).filter { Core.isMedia(URL(fileURLWithPath: $0)) }
    }

    private func ask(_ name: String, _ files: [String], _ error: AutoreleasingUnsafeMutablePointer<NSString>) {
        if Extensions.shared.has(name) { Extensions.shared.ask(name, ["paths": files]) } else { error.pointee = "This needs the Advanced Metadata Manager extension, which you can get in Rise Player’s settings." }
    }

    @objc func getInfo(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let files = files(board)
        if files.isEmpty { error.pointee = "These aren’t music or video files." } else { ask("amm.open", files, error) }
    }

    @objc func convert(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let files = files(board)
        if files.isEmpty { error.pointee = "These aren’t music or video files." } else { ask("amm.convert", files, error) }
    }
}
