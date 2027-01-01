import AppKit

/// The menu bar. Items that depend on what plays or on the open page are made as their menu opens, and those that
/// can't be used are dimmed.
@MainActor
enum MainMenu {
    private static var root: RootViewController? { RootViewController.current }

    private static func item(_ title: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, _ refresh: ((ActionItem) -> Bool)? = nil, _ act: @escaping () -> Void) -> ActionItem {
        let item = ActionItem(title, handler: act)
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = flags
        item.refresh = refresh
        return item
    }

    /// Only its key counts, for one that is typed in two ways.
    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private static func standard(_ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = flags
        return item
    }

    /// One of the commands. Those without a key of their own have the one that was chosen for them in Settings.
    private static func command(_ id: String, _ title: String? = nil, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = Shortcuts.item(id, title)
        if !key.isEmpty {
            item.identifier = nil
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = flags
        }
        return item
    }

    /// Says Show or Hide, by whether what the command shows is there.
    private static func showing(_ id: String, _ name: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = command(id, "Show " + name, key, flags)
        (item as? ActionItem)?.refresh = { item in
            guard let command = Commands.all[id] else { return false }
            item.title = (command.isOn() ? "Hide " : "Show ") + name
            return command.isAvailable()
        }
        return item
    }

    private static func holder(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.title = title
        holder.submenu = menu
        return holder
    }

    /// Groups of items with lines in between. What the parts add comes after the group before `place`.
    private static func menu(_ title: String, _ groups: [[NSMenuItem]], _ place: Menus.Place? = nil, after group: Int? = nil) -> NSMenuItem {
        let menu = NSMenu()
        for (index, items) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            items.forEach(menu.addItem)
        }
        if let place { GrowingMenu.grow(menu, place, after: group.flatMap { groups[$0].last }) }
        return holder(title, menu)
    }

    /// The main window may have been closed while the music went on.
    private static func showWindow() {
        guard let window = ToolWindows.main, !window.isVisible else { return }
        window.makeKeyAndOrderFront(nil)
    }

    private static func go(_ title: String, _ key: String, _ page: Page) -> NSMenuItem {
        item(title, key) { showWindow(); root?.go(page) }
    }

    static func make() -> NSMenu {
        let bar = NSMenu()
        [app, file, edit, view, playback, window, help].forEach { bar.addItem($0()) }
        return bar
    }

    private static func app() -> NSMenuItem {
        let services = NSMenu()
        NSApp.servicesMenu = services
        return menu("Rise Player", [
            [item("About Rise Player") { SettingsPart.about() }, item("Check for Updates…") { Updates.shared.look(isAsked: true) }],
            [command("settings", nil, ","), command("streaming.accounts")],
            [holder("Services", services)],
            [standard("Hide Rise Player", #selector(NSApplication.hide(_:)), "h"),
             standard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
             standard("Show All", #selector(NSApplication.unhideAllApplications(_:)))],
            [standard("Quit Rise Player", #selector(NSApplication.terminate(_:)), "q")],
        ])
    }

    private static func file() -> NSMenuItem {
        menu("File", [
            [command("newPlaylist", nil, "n"), command("openFiles"), command("openAddress", nil, "u"), command("openDisc", nil, "d", [.command, .shift])],
            [command("openFolder", nil, "o", [.command, .shift]), command("importPlaylist"), item("Rescan Library", "r") { Library.shared.scan() }, command("clearRecent")],
            [command("getInfo", nil, "i"), command("showInFinder"), command("share"), command("convert")],
            [command("copyDisc"), command("eject", nil, "e")],
            [standard("Close Window", #selector(NSWindow.performClose(_:)), "w")],
        ], .file, after: 3)
    }

    private static func edit() -> NSMenuItem {
        menu("Edit", [
            [standard("Undo", Selector(("undo:")), "z"), standard("Redo", Selector(("redo:")), "z", [.command, .shift])],
            // For whatever has the keyboard: songs, or text.
            [standard("Cut", #selector(NSText.cut(_:)), "x"), standard("Copy", #selector(NSText.copy(_:)), "c"), standard("Paste", #selector(NSText.paste(_:)), "v"),
             standard("Delete", #selector(NSText.delete(_:))), standard("Select All", #selector(NSText.selectAll(_:)), "a")],
            [item("Find", "f") { showWindow(); root?.focusSearch() }],
        ])
    }

    private static func view() -> NSMenuItem {
        let pages: [(String, Page)] = [("Home", .home), ("Playlists", .playlists), ("Songs", .songs), ("Albums", .albums), ("Artists", .artists), ("All Videos", .videos)]
        let places = menu("Go To", [pages.enumerated().map { index, page in go(page.0, "\(index + 1)", page.1) }], .go)
        return menu("View", [
            [places, item("Back", "[", .command, { _ in root?.canGoBack ?? false }) { root?.back() },
             item("Forward", "]", .command, { _ in root?.canGoForward ?? false }) { root?.forward() }],
            [showing("nowPlaying", "Now Playing", "p", [.command, .shift]), showing("queue", "Queue"), showing("lyrics", "Lyrics")],
            [item("Zoom In", "+", .command, { _ in root?.canZoom(1) ?? false }) { root?.zoom(1) }, hidden(item("Zoom In Without Shift", "=", .command, { _ in root?.canZoom(1) ?? false }) { root?.zoom(1) }),
             item("Zoom Out", "-", .command, { _ in root?.canZoom(-1) ?? false }) { root?.zoom(-1) }],
            [item("Hide Sidebar", "s", [.command, .control], { item in
                item.title = root?.isSidebarShown == false ? "Show Sidebar" : "Hide Sidebar"
                return root?.isShowingPlayer == false
            }) { root?.toggleSidebar() },
             item("Icons Only in Sidebar", "", .command, { item in
                item.state = Settings.shared.string("Hub.Pane") == "Icons" ? .on : .off
                return root?.isSidebarShown ?? false
             }) { Settings.shared.set("Hub.Pane", Settings.shared.string("Hub.Pane") == "Icons" ? "Auto" : "Icons") },
             command("customiseSidebar"), command("customise")],
            // AppKit has this say Exit while the window fills the screen.
            [standard("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])],
        ], .view, after: 0)
    }

    private static func usable(_ names: [String]) -> String? { names.first { root?.canUse(tool: $0) == true } }

    private static func playback() -> NSMenuItem {
        let play = command("playPause")
        (play as? ActionItem)?.refresh = { item in
            item.title = Player.shared.isPlaying ? "Pause" : "Play"
            return Player.shared.now != nil
        }
        PlaybackMenu.shared.fixed = [
            play, command("stop", nil, "."), .separator(),
            item("Play Everything on This Page", "", .command, { _ in usable(["Play All", "Play"]) != nil }) { usable(["Play All", "Play"]).map { root?.use(tool: $0) } },
            item("Shuffle Everything on This Page", "", .command, { _ in usable(["Shuffle"]) != nil }) { root?.use(tool: "Shuffle") }, .separator(),
            command("next"), command("previous"), command("skipForward"), command("skipBack"), .separator(),
            command("volumeUp"), command("volumeDown"), command("mute"), .separator(),
        ]
        let menu = NSMenu()
        menu.delegate = PlaybackMenu.shared
        PlaybackMenu.shared.menuNeedsUpdate(menu)
        return holder("Playback", menu)
    }

    private static func window() -> NSMenuItem {
        let made = menu("Window", [
            [standard("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"), standard("Zoom", #selector(NSWindow.performZoom(_:)))],
            [item("Show Main Window", "0") { ToolWindows.main?.makeKeyAndOrderFront(nil) }, showing("compactOverlay", "Pop-Out Player"),
             command("mediaInformation"), command("console"), command("activity", nil, "0", [.command, .option])],
            [standard("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))],
        ])
        NSApp.windowsMenu = made.submenu
        return made
    }

    private static func help() -> NSMenuItem {
        let made = menu("Help", [], .help)
        NSApp.helpMenu = made.submenu
        SettingsSearch.shared.start()
        return made
    }
}
