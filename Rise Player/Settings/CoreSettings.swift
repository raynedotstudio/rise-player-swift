import AppKit

/// Which version of the Rust core the app runs on, and a newer one to install. It is used from the next start.
@MainActor
enum CoreSettings {
    private struct Release: Decodable { var version: String; var url: String }
    private enum Stage { case known, checking, latest, unreachable, available(Release), installing(Release), refused(Release) }

    static let releases = "https://github.com/raynedotstudio/rise-player-core/releases"
    private static var stage = Stage.known
    private static var hasLooked = false
    private static var waits: Bool { CoreFiles.next != CoreFiles.running }

    static var words: String {
        let own = CoreFiles.running.map { "Version \($0.shown)" } ?? "Interface version \(rise_abi_version())"
        switch stage {
        case .checking: return own + " · Checking for updates…"
        case .installing(let release): return own + " · Downloading version \(shownVersion(release.version))…"
        case .refused: return own + " · Couldn’t install the update"
        default: break
        }
        if waits, let next = CoreFiles.next { return own + " · Relaunch to use version \(next.shown)" }
        switch stage {
        case .latest: return own + " · Up to date"
        case .unreachable: return own + " · Couldn’t check for updates"
        case .available(let release): return own + " · Version \(shownVersion(release.version)) is available"
        default: return own + (CoreFiles.failed.map { " · Rise Player didn’t start with version \($0.shown), so it went back to this one" } ?? "")
        }
    }

    /// What the button does next.
    static var action: String {
        switch stage {
        case .checking: break
        case .installing, .refused: return "Install"
        default:
            if waits { return "Relaunch" }
            if case .available = stage, CoreFiles.canInstall { return "Install" }
        }
        return "Check for Updates"
    }

    static var groups: [SettingsGroup] {
        let details = CoreFiles.canInstall ? "A newer version is used from the next start" : "Newer versions come with updates of Rise Player"
        var rows = [
            SettingsRow(title: "Rise core", details: details, words: "rust version update install relaunch") {
                let said = label("", 12, .regular, .secondaryLabelColor)
                said.maximumNumberOfLines = 3
                said.lineBreakMode = .byWordWrapping
                said.alignment = .right
                said.preferredMaxLayoutWidth = 300
                let spinner = NSProgressIndicator()
                spinner.style = .spinning
                spinner.controlSize = .small
                spinner.isDisplayedWhenStopped = false
                spinner.setAccessibilityLabel("Working")
                weak var button: NSButton?
                let show = {
                    said.stringValue = words
                    button?.title = action
                    button?.setAccessibilityLabel(action == "Check for Updates" ? "Check for updates of the core" : "\(action) the core")
                    switch stage {
                    case .checking, .installing: button?.isEnabled = false; spinner.startAnimation(nil)
                    default: button?.isEnabled = true; spinner.stopAnimation(nil)
                    }
                }
                let made = LibrarySettings.push("Check for Updates") { _ in
                    Task {
                        await act(show)
                        show()
                        NSAccessibility.post(element: said, notification: .announcementRequested, userInfo: [.announcement: words])
                    }
                }
                button = made
                if !hasLooked, Settings.shared.bool("App.CheckForUpdates"), Streaming.isOnline, !waits, case .known = stage {
                    hasLooked = true
                    Task { await act(show); show() }
                }
                let buttons = stack(.horizontal, 8, [spinner, made])
                buttons.setHuggingPriority(.required, for: .horizontal)
                let column = stack(.vertical, 5, [said, buttons])
                column.alignment = .trailing
                return (column, show)
            },
        ]
        if CoreFiles.running != CoreFiles.builtIn {
            rows.append(.button("The core Rise Player came with", "Version \(CoreFiles.builtIn?.shown ?? ""), from the next start", "Go Back") { _ in
                CoreFiles.useBuiltIn()
                stage = .known
                Restart.now()
            })
        }
        rows.append(.button("Releases", "What is new in each version of the core", "Open GitHub") { _ in Links.open(releases) })
        return [SettingsGroup("Core", rows)]
    }

    private static func act(_ show: () -> Void) async {
        switch stage {
        case .checking, .installing: return
        case .refused(let release): await install(release, show)
        case .available(let release) where !waits && CoreFiles.canInstall: await install(release, show)
        default:
            if waits { return Restart.now() }
            stage = .checking
            show()
            stage = await look()
        }
    }

    #if DEBUG
    /// For checks: as if this had been found.
    static func pretend(_ version: String, at url: String) { stage = .available(Release(version: version, url: url)) }
    #endif

    private static func look() async -> Stage {
        guard Streaming.isOnline, let data = try? await Streaming.shared.ask("newerCore") else { return .unreachable }
        guard let found = try? Core.decode(Release?.self, data) else { return .latest }
        return .available(found)
    }

    private static func install(_ release: Release, _ show: () -> Void) async {
        stage = .installing(release)
        show()
        let version = try? await Streaming.shared.ask("installCore", ["url": release.url, "folder": CoreFiles.folder])
        let name = version.flatMap { try? Core.decode(String.self, $0) }
        let isUsable = await Task.detached { name.map(CoreFiles.use) ?? false }.value
        stage = isUsable ? .known : .refused(release)
    }
}
