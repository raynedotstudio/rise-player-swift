import AppKit

/// The tools around playing: discs, extensions and plugins, and what extensions bring: info and tags, converting and devices.
@MainActor
enum ToolsPart {
    private static let extensions = Extensions.shared

    /// The device whose page is open, if it is one that can be put out.
    private static var device: CustomPage? {
        guard case .custom(let page) = RootViewController.current?.page, extensions.canEject(page) else { return nil }
        return page
    }

    static func start() {
        Commands.add("getInfo", "Get Info", "info.circle", available: { extensions.has(.tags) && !chosen.isEmpty }) { extensions.ask("amm.open", ["paths": chosen]) }
        Commands.add("convert", "Convert…", "arrow.triangle.2.circlepath", available: { extensions.ask("amm.canConvert", ["paths": chosen]) as? Bool == true }) { extensions.ask("amm.convert", ["paths": chosen]) }
        Commands.add("showInFinder", "Show in Finder", "folder", available: { !chosen.isEmpty }) {
            NSWorkspace.shared.activateFileViewerSelecting(chosen.prefix(50).map { URL(fileURLWithPath: $0) })
        }
        Commands.add("activity", "Activity", "list.bullet.rectangle") { Activity.shared.show() }

        Commands.add("openDisc", "Open Disc…", "opticaldisc") { Discs.shared.open() }
        Commands.add("eject", "Eject", "eject", available: { device != nil || Discs.shared.chosen != nil }) {
            if let device { extensions.ask("devices.eject", ["page": device.id]) } else if let disc = Discs.shared.chosen { Discs.shared.eject(disc) }
        }
        Commands.add("copyDisc", "Copy CD…", "square.and.arrow.down", available: { !Discs.shared.audio.isEmpty }) {
            if let disc = Discs.shared.audio.first(where: { $0.page == Discs.shared.chosen }) ?? Discs.shared.audio.first { Discs.shared.copy(disc) }
        }
        Commands.add("addPlugin", "Add mpv Plugin…", "scroll") { Plugins.choose() }
        Commands.add("openPluginsFolder", "Open Plugins Folder", "folder") { Plugins.openFolder() }
        Commands.add("installExtension", "Install Extension…", "puzzlepiece.extension") { Extensions.shared.choose() }

        SettingsExtras.add(to: .components, title: "Extensions") { ExtensionsView() }
        SettingsExtras.add(to: .components, title: "mpv plugins") { PluginsView() }

        FinderServices.start()
        DiscControls.shared.start()
        Extensions.shared.start()
        // A test, which has data of its own, leaves what is plugged in alone.
        if ProcessInfo.processInfo.environment["RISE_DATA_DIR"] == nil {
            Discs.shared.watch()
            Updates.shared.start()
        }

        Menus.add(to: .go) {
            (Places.devices + Places.discs).map { page in ActionItem(page.title) { RootViewController.current?.go(.custom(page)) } }
        }
        Menus.add(to: .file) { Extensions.shared.menu }
        let files = { (entries: [Entry]) in entries.flatMap(\.paths).filter { !$0.contains("://") } }
        Menus.addForEntries(.main) { entries in
            let paths = files(entries)
            return paths.isEmpty || !extensions.has(.tags) ? [] : [ActionItem("Get Info", Icon.info) { extensions.ask("amm.open", ["paths": paths]) }]
        }
        Menus.addForEntries(.more) { entries in
            let paths = files(entries)
            return paths.isEmpty || !extensions.has(.tags) ? [] : [ActionItem("Convert…", Icon.convert) { extensions.ask("amm.convert", ["paths": paths]) }]
        }
    }

    /// A command as a menu item, dimmed while it can't be used.
    static func item(_ id: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        guard let command = Commands.all[id] else { return .separator() }
        let item = ActionItem(command.title, on: command.isOn()) { Commands.run(id) }
        item.refresh = { _ in command.isAvailable() }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = flags
        return item
    }

    /// The files that a command of the menu bar is for: those selected in a list, or else what the page is
    /// about, or what plays.
    static var chosen: [String] {
        let local = { (paths: [String]) in paths.filter { !$0.contains("://") } }
        if let table = ToolWindows.main?.firstResponder as? SongTable, let page = table.delegate as? SongListPage, !page.selected.isEmpty {
            return local(page.selected.flatMap { page.songs[$0].paths })
        }
        if let grid = ToolWindows.main?.firstResponder as? CardGrid, let page = grid.delegate as? GridPage {
            let files = local(page.selectedItems.flatMap(\.files))
            if !files.isEmpty { return files }
        }
        if let root = RootViewController.current, !root.isShowingPlayer, case .album(let album) = root.page { return local(album.paths) }
        return local(Player.shared.now.map { [$0.path] } ?? [])
    }
}
