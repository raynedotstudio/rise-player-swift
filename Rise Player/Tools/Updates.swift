import AppKit

/// Looks whether there is a newer version of the app, and of its extensions. It says so and opens the page to
/// get it from; nothing is installed by itself.
@MainActor
final class Updates {
    static let shared = Updates()
    static let releases = "https://github.com/raynedotstudio/rise-player-swift/releases"

    struct Release: Equatable { var version: String; var page: String }
    private enum Answer { case newer(Release), latest, unreachable }

    private var isLooking = false

    /// Once, a little after the app has started, so that it is not in the way of that.
    func start() {
        guard Settings.shared.bool("App.CheckForUpdates") else { return }
        Task {
            try? await Task.sleep(for: .seconds(6))
            guard Streaming.isOnline else { return }
            look(isAsked: false)
            await Extensions.shared.lookForUpdates()
        }
    }

    /// When the listener asked, the answer comes in any case.
    func look(isAsked: Bool) {
        guard !isLooking else { return }
        isLooking = true
        Task {
            let answer = await ask()
            isLooking = false
            isAsked ? tell(answer) : announce(answer)
        }
    }

    private func ask() async -> Answer {
        guard Streaming.isOnline, let url = URL(string: "https://api.github.com/repos/raynedotstudio/rise-player-swift/releases?per_page=20") else { return .unreachable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("RiseMediaPlayer", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, answer) = try? await URLSession.shared.data(for: request), (answer as? HTTPURLResponse)?.statusCode == 200 else { return .unreachable }
        return Self.newest(in: data, after: AboutSettings.version).map(Answer.newer) ?? .latest
    }

    /// The newest release after `current`. Who has a finished version is only told of finished ones.
    /// The version says which those are, as GitHub has previews as full releases.
    nonisolated static func newest(in data: Data, after current: String) -> Release? {
        struct Listed: Decodable { var tag_name: String; var html_url: String; var draft: Bool; var prerelease: Bool }
        let numbers = { (version: String) in version.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 } }
        let isEarly = { (version: [Int]) in version.count > 2 && version[2] < 300 }
        let own = numbers(current), takesEarly = isEarly(own)
        let listed = ((try? JSONDecoder().decode([Listed].self, from: data)) ?? []).filter { !$0.draft && ($0.prerelease ? takesEarly : true) && $0.html_url.hasPrefix("https://github.com/") }
        let found = listed.map { Release(version: String($0.tag_name.drop { $0 == "v" || $0 == "V" }), page: $0.html_url) }
        return found.filter { own.lexicographicallyPrecedes(numbers($0.version)) && (takesEarly || !isEarly(numbers($0.version))) }.max { numbers($0.version).lexicographicallyPrecedes(numbers($1.version)) }
    }

    private func announce(_ answer: Answer) {
        guard case .newer(let release) = answer else { return }
        Notices.show("New version of Rise Player", "Version \(shownVersion(release.version)) is available.", symbol: "arrow.down.circle", action: "Open Release Page") { Links.open(release.page) }
    }

    private func tell(_ answer: Answer) {
        let alert = NSAlert()
        var page: String?
        switch answer {
        case .newer(let release):
            page = release.page
            alert.messageText = "A new version of Rise Player is available"
            alert.informativeText = "You have \(shownVersion(AboutSettings.version)), and version \(shownVersion(release.version)) is out. Download it from its release page."
            alert.addButton(withTitle: "Open Release Page")
            alert.addButton(withTitle: "Later")
        case .latest:
            alert.messageText = "Rise Player is up to date"
            alert.informativeText = "\(shownVersion(AboutSettings.version)) is the newest version."
        case .unreachable:
            alert.messageText = "Couldn’t check for updates"
            alert.informativeText = "Check your internet connection, then try again."
        }
        let done = { (answer: NSApplication.ModalResponse) in if let page, answer == .alertFirstButtonReturn { Links.open(page) } }
        if let window = NSApp.keyWindow ?? ToolWindows.main, window.attachedSheet == nil { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }
}
