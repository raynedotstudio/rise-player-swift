import AppKit
import UniformTypeIdentifiers

/// What can be done with songs, albums, artists and videos, wherever they are shown.
extension Actions {
    private static var undo: UndoManager? { window?.undoManager }

    /// Has the window's Undo take back what was done, and Redo do it again.
    static func undoable(_ name: String, back: @escaping () -> Void, again: @escaping () -> Void) {
        guard let undo, let target = window else { return }
        undo.registerUndo(withTarget: target) { _ in
            MainActor.assumeIsolated {
                back()
                undoable(name, back: again, again: back)
            }
        }
        undo.setActionName(name)
    }

    static func play(_ entries: [Entry], shuffled: Bool = false) {
        Task {
            // An album knows its songs, but not their order.
            let paths = await Library.shared.ask { catalog in
                entries.flatMap { $0.isAlbum ? catalog.songs(ofAlbum: $0.paths).compactMap(\.paths.first) : $0.paths }
            } ?? entries.flatMap(\.paths)
            Player.shared.play(paths, shuffled: shuffled)
        }
    }

    // MARK: The menu

    static func addToMenu(_ paths: [String], name: String? = nil) -> [NSMenuItem] {
        let playlists = Playlists.all().filter { !Playlists.isFavourites($0) }
        let canKeep = (try? Core.call("media.canKeep", ["paths": paths])).flatMap(Core.object) as? Bool ?? true
        var items: [NSMenuItem] = [ActionItem("Queue", Icon.playLast) { Player.shared.enqueue(paths, next: false) }]
        if canKeep {
            items += [.separator(), ActionItem("New Playlist…", Icon.new) { newPlaylist(paths, name: name) }]
                + playlists.map { playlist in ActionItem(playlist.name, Icon.playlist) { add(paths, to: playlist) } }
        }
        items.first?.isEnabled = !paths.isEmpty
        return items
    }

    /// Where a menu is opened, which has some of it at hand already: a page its big buttons, and the bar the song that plays.
    enum MenuPlace { case list, page, bar }

    /// What can be done with some songs, an album or an artist: the usual first, and the rest under More. `remove` takes them out
    /// of where they are shown, and `arrange` moves them there.
    static func menu(_ entries: [Entry], play: @escaping () -> Void, in place: MenuPlace = .list, arrange: [NSMenuItem] = [], remove: NSMenuItem? = nil, recent: Bool = false) -> NSMenu {
        let paths = entries.flatMap(\.paths)
        let one = entries.count == 1 ? entries.first : nil
        var items: [NSMenuItem] = []
        if place == .list {
            items.append(ActionItem("Play", Icon.play, handler: play))
            if paths.count > 1 { items.append(ActionItem("Shuffle", Icon.shuffle) { Player.shared.play(paths, shuffled: true) }) }
        }
        if place != .bar { items.append(ActionItem("Play Next", Icon.playNext) { Player.shared.enqueue(paths, next: true) }) }
        if place != .page { items.append(submenu("Add To", Icon.addTo, addToMenu(paths, name: one.map(\.title)))) }
        items += favouriteItems(entries) + [.separator()]
        if let one { items += goingItems(one) + [.separator()] }
        items.append(submenu("Share", Icon.share, shareItems(entries)))
        items += Menus.items(.main, for: entries)

        let here = remove ?? (recent ? ActionItem("Remove from Recently Played", Icon.forget) { paths.forEach { Settings.shared.forgetRecent($0) } } : nil)
        let files = paths.filter { Core.source(of: $0).actions & CanDo.delete != 0 }
        let trash = files.isEmpty ? [] : [ActionItem("Move to Trash…", Icon.trash) { self.trash(files) }]
        // What takes them from here is what is meant here, and the files are further away.
        items.append(submenu("More", Icon.more, moreItems(entries, arrange) + (here == nil ? [] : [.separator()] + trash)))
        items += [.separator()] + (here.map { [$0] } ?? trash)
        return .brief(items)
    }

    static func goingItems(_ one: Entry) -> [NSMenuItem] {
        guard !one.isVideo, !one.isPerson else { return [] }
        var items: [NSMenuItem] = []
        if !one.album.isEmpty, !one.isAlbum { items.append(ActionItem("Go to Album", Icon.album) { openAlbum(of: one) }) }
        let artists = (Library.shared.recent()?.artists(of: one) ?? []).filter { !$0.isEmpty }
        if artists.count == 1, let artist = artists.first {
            items.append(ActionItem("Go to Artist", Icon.artist) { openArtist(artist) })
        } else if !artists.isEmpty {
            items.append(submenu("Go to Artist", Icon.artist, artists.prefix(12).map { artist in ActionItem(artist) { openArtist(artist) } }))
        }
        return items
    }

    static func moreItems(_ entries: [Entry], _ arrange: [NSMenuItem] = []) -> [NSMenuItem] {
        let paths = entries.flatMap(\.paths)
        var items: [NSMenuItem] = []
        let files = paths.filter { Core.source(of: $0).actions & CanDo.showInFolder != 0 }
        if let first = files.first {
            items.append(ActionItem("Show in Finder", Icon.finder) {
                NSWorkspace.shared.activateFileViewerSelecting(files.prefix(50).map { URL(fileURLWithPath: $0) })
            })
            if files.count <= 20 { items.append(submenu("Open With", Icon.openIn, openWith(files, first))) }
        }
        if entries.count == 1, let one = entries.first, let elsewhere = one.elsewhere, !elsewhere.isEmpty {
            items.append(submenu("Play From", "arrow.triangle.branch", playFrom(one, elsewhere)))
        }
        items += Menus.items(.more, for: entries) + [.separator()] + suggestItems(entries) + [.separator()] + arrange
        let actions = paths.prefix(200).map { Core.source(of: $0).actions }
        if actions.allSatisfy({ $0 & CanDo.hide != 0 }), entries.contains(where: { $0.isLocal }) {
            items += [.separator(), ActionItem("Hide from Library", Icon.hide) { hide(paths) }]
        }
        return items
    }

    /// The core's `RiseMediaAction`.
    private enum CanDo {
        static let showInFolder: UInt32 = 1 << 7
        static let hide: UInt32 = 1 << 10
        static let delete: UInt32 = 1 << 11
    }

    private static func playFrom(_ entry: Entry, _ elsewhere: [String]) -> [NSMenuItem] {
        let names = [1: "This Mac", 2: "Apple Music", 4: "Spotify", 8: "Internet"]
        return (entry.paths.prefix(1) + elsewhere).map { path in
            let place = ((try? Core.call("media.placeOf", ["path": path])).flatMap(Core.object) as? NSNumber)?.intValue ?? 1
            return ActionItem(names[place] ?? "This Mac") { Player.shared.play([path]) }
        }
    }

    static func favouriteItems(_ entries: [Entry]) -> [NSMenuItem] {
        let paths = entries.filter { !$0.isVideo }.flatMap(\.paths)
        guard !paths.isEmpty else { return [] }
        let known = Set(Playlists.favouritePaths().map { $0.lowercased() })
        // Whichever of a song's copies was marked, the song is a favourite.
        let copies = paths.count == 1 ? entries.first { !$0.isVideo }?.elsewhere ?? [] : []
        let marked = (paths + copies).filter { known.contains($0.lowercased()) }
        return [paths.allSatisfy { known.contains($0.lowercased()) } || paths.count == 1 && !marked.isEmpty
            ? ActionItem("Remove from Favourites", Icon.unfavourite) { favourite(marked, false) }
            : ActionItem("Add to Favourites", Icon.favourite) { favourite(paths, true) }]
    }

    private static func suggestItems(_ entries: [Entry]) -> [NSMenuItem] {
        let songs = entries.filter { !$0.isVideo }
        let paths = songs.flatMap(\.paths)
        guard !paths.isEmpty, songs.count <= 200, (try? Core.call("media.canSuggest", ["paths": paths])).flatMap(Core.object) as? Bool == true else { return [] }
        // An album or an artist stands for its songs, each of which has its own name.
        let named = songs.flatMap { song in
            song.paths.count == 1 && !song.isAlbum && !song.isPerson ? [["path": song.paths[0], "title": song.title, "artist": song.artist]]
                : (Library.shared.recent()?.rows(for: song.paths) ?? []).map { ["path": $0.paths.first ?? "", "title": $0.title, "artist": $0.artist] }
        }
        return suggestItems(named: named, songs.count == 1 ? songs[0].title : Format.count(songs.count, "item"))
    }

    /// For songs by their path, title and artist.
    static func suggestItems(named: [[String: String]], _ title: String) -> [NSMenuItem] {
        guard !named.isEmpty else { return [] }
        let said = Settings.shared.call("suggestions.saidOf", ["songs": named]) as? String
        return [("Suggest Less", "less", "“\(title)” will be suggested less"), ("Never Suggest", "never", "“\(title)” won’t be suggested")].map { name, value, words in
            ActionItem(name, on: said == value) {
                _ = Settings.shared.call("suggestions.set", ["songs": named, "suggest": said == value ? "normally" : value])
                Notices.show(said == value ? "“\(title)” can be suggested again" : words, "", symbol: "sparkles")
            }
        }
    }

    static func favourite(_ paths: [String], _ add: Bool) {
        let change = { (add: Bool) in
            trying("Couldn’t change your favourites") { try add ? Playlists.addFavourites(paths) : Playlists.removeFavourites(paths) }
        }
        change(add)
        undoable(add ? "Add to Favourites" : "Remove from Favourites", back: { change(!add) }, again: { change(add) })
        Notices.show(add ? "Added to Favourites" : "Removed from Favourites", Format.count(paths.count, "song"), symbol: add ? "star.fill" : "star.slash")
    }

    // MARK: Sharing

    static func shareItems(_ entries: [Entry]) -> [NSMenuItem] {
        let paths = entries.flatMap(\.paths)
        let links = paths.prefix(20).compactMap { (try? Core.call("media.publicLink", ["path": $0])).flatMap(Core.object) as? String }.compactMap(URL.init)
        let files = paths.filter { !$0.contains("://") }.map { URL(fileURLWithPath: $0) }
        let what: [Any] = files.isEmpty ? links : files.count <= 200 ? files : []
        var items: [NSMenuItem] = what.isEmpty ? [] : [shareItem(what)]
        items.append(ActionItem("Copy Info", Icon.copy) { copy(info(entries)) })
        let online = Menus.items(.share, for: entries)
        if let link = links.first, links.count == 1, !online.contains(where: { $0.title == "Copy Link" }) {
            items.append(ActionItem("Copy Link", Icon.link) { copy(link.absoluteString) })
        }
        return items + online
    }

    private static func shareItem(_ what: [Any]) -> NSMenuItem {
        let share = NSSharingServicePicker(items: what).standardShareMenuItem
        share.image = symbol(Icon.share, 13)
        return share
    }

    /// A line for each, as one would write it to a friend.
    static func info(_ entries: [Entry]) -> String {
        entries.map { [$0.title, $0.isPerson ? "" : $0.artist, $0.isAlbum || $0.isPerson ? "" : $0.album].filter { !$0.isEmpty }.joined(separator: " – ") }.joined(separator: "\n")
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The files for the Finder, and a line for each wherever text is wanted.
    static func copy(_ entries: [Entry]) {
        let files = entries.flatMap(\.paths).filter { !$0.contains("://") }.map { NSURL(fileURLWithPath: $0) }
        guard !files.isEmpty else { return copy(info(entries)) }
        let items = files.enumerated().map { place, url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString ?? "", forType: .fileURL)
            if place == 0 { item.setString(info(entries), forType: .string) }
            return item
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items)
    }

    private static func openWith(_ files: [String], _ first: String) -> [NSMenuItem] {
        let urls = files.map { URL(fileURLWithPath: $0) }
        let own = Bundle.main.bundleURL
        let usual = NSWorkspace.shared.urlForApplication(toOpen: urls[0])
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: urls[0]).filter { $0 != own && $0 != usual }
        apps.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        func item(_ app: URL) -> NSMenuItem {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = ActionItem(name) { NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            return item
        }
        var items = [usual].compactMap { $0 }.filter { $0 != own }.map(item)
        if !items.isEmpty, !apps.isEmpty { items.append(.separator()) }
        items += apps.prefix(20).map(item)
        return items + [.separator(), ActionItem("Other…") {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            panel.prompt = "Open"
            let done = { (answer: NSApplication.ModalResponse) in
                if answer == .OK, let app = panel.url { NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            }
            if let window { panel.beginSheetModal(for: window, completionHandler: done) } else { panel.begin(completionHandler: done) }
        }]
    }

    // MARK: Taking away

    static func hide(_ paths: [String]) {
        Library.shared.hide(paths)
        undoable("Hide from Library", back: { Library.shared.unhide(paths) }, again: { Library.shared.hide(paths) })
        Notices.show("Hidden from your library", "The files stay on your Mac.", symbol: "eye.slash", action: "Undo") { Library.shared.unhide(paths) }
    }

    /// Files go to the Trash. Those that cannot, such as on a drive without one, are only deleted once that
    /// was asked too.
    static func trash(_ files: [String]) {
        let name = files.count == 1 ? "“\((files[0] as NSString).lastPathComponent)”" : Format.count(files.count, "file")
        confirm("Move \(name) to the Trash?", "You can put \(files.count == 1 ? "it" : "them") back from there.", "Move to Trash") {
            if let now = Player.shared.now, files.contains(now.path) { Player.shared.stop() }
            Task.detached {
                let left = (try? Core.call("system.moveToBin", ["paths": files])).flatMap(Core.object) as? [String] ?? files
                await MainActor.run {
                    Library.shared.scan()
                    // One that stayed for another reason, such as being locked, is not to be deleted instead.
                    let stuck = left.filter(hasTrash), others = left.filter { !hasTrash($0) }
                    if !stuck.isEmpty {
                        let what = stuck.count == 1 ? "“\((stuck[0] as NSString).lastPathComponent)”" : Format.count(stuck.count, "file")
                        Notices.show("Couldn't move \(what) to the Trash", "It may be locked, or in a folder you can't change.", symbol: "exclamationmark.triangle")
                    }
                    if !others.isEmpty { deleteForGood(others) }
                }
            }
        }
    }

    private static func hasTrash(_ file: String) -> Bool {
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: URL(fileURLWithPath: file), create: false)) != nil
    }

    private static func deleteForGood(_ files: [String]) {
        confirm("Delete \(Format.count(files.count, "file")) for good?", "There is no Trash where \(files.count == 1 ? "it is" : "they are"), so this can’t be undone.", "Delete") {
            Task.detached {
                var why: String?
                do { _ = try Core.call("system.delete", ["paths": files]) } catch { why = error.localizedDescription }
                let problem = why
                await MainActor.run {
                    Library.shared.scan()
                    if let problem { Notices.show("Couldn’t delete everything", problem, symbol: "exclamationmark.triangle") }
                }
            }
        }
    }

    // MARK: Going there

    /// A page is opened in the window, which the pop-out player may have put away.
    private static func leavePopOut() { if PopOut.shared.isShown { PopOut.shared.giveBack() } }

    static func openAlbum(of song: Entry) {
        guard let path = song.paths.first else { return }
        Task {
            let album = await Library.shared.ask { $0.album(of: path, title: song.album, artist: song.artist) }
            if let album, let album {
                leavePopOut()
                RootViewController.current?.go(.album(album))
            } else if Streaming.isOn, let link = ([path] + (song.elsewhere ?? [])).first(where: { Service(path: $0) != nil }) {
                leavePopOut()
                Online.openAlbum(of: link)
            } else {
                Notices.show("This album isn’t in your library", song.album, symbol: "square.stack")
            }
        }
    }

    static func openArtist(_ name: String) {
        Task {
            // However the song writes the name, the page is that of the artist in the library.
            let known = await Library.shared.ask { $0.person(name)?.title } ?? nil
            leavePopOut()
            RootViewController.current?.go(.artist(known ?? name))
        }
    }

    // MARK: Playlists

    static func newPlaylist(_ paths: [String] = [], name: String? = nil) {
        guard let host = RootViewController.current else { return }
        host.presentAsSheet(PlaylistSheet(paths: paths, name: name))
    }

    static func add(_ paths: [String], to playlist: Playlist) {
        trying("Couldn’t add to the playlist") {
            let before = Set(Playlists.entries(playlist))
            try Playlists.add(paths, to: playlist)
            let new = paths.filter { !before.contains($0) }
            guard !new.isEmpty else {
                Notices.show("Already in “\(playlist.name)”", Format.count(paths.count, "song"), symbol: "checkmark.circle")
                return
            }
            undoable("Add to Playlist", back: {
                let wanted = Set(new)
                let places = Playlists.entries(playlist).enumerated().filter { wanted.contains($0.element) }.map(\.offset)
                trying("Couldn’t change the playlist") { try Playlists.removeEntries(places, of: playlist) }
            }, again: { trying("Couldn’t change the playlist") { try Playlists.add(new, to: playlist) } })
            Notices.show("Added to “\(playlist.name)”", Format.count(new.count, "song"), symbol: "text.badge.plus")
        }
    }

    static func importPlaylist() {
        panel("Import", folders: false, files: true, types: ["m3u", "m3u8", "pls", "xspf", "wpl", "zpl"].compactMap { UTType(filenameExtension: $0) }) { urls in
            for url in urls {
                let before = Playlists.all().count
                trying("Couldn’t import the playlist") {
                    try Playlists.importFile(url.path)
                    if Playlists.all().count == before { Notices.show("Nothing was imported", "“\(url.lastPathComponent)” has nothing to play, or is one of your playlists already.", symbol: "music.note.list") }
                }
            }
        }
    }

    static func menu(for playlist: Playlist, in place: MenuPlace = .list) -> NSMenu {
        let paths = Playlists.entries(playlist)
        let files = paths.filter { !$0.contains("://") }.map { URL(fileURLWithPath: $0) }
        let has = !paths.isEmpty, isOwn = !Playlists.isFavourites(playlist)
        var items: [NSMenuItem] = place == .page ? [] : [
            ActionItem("Play", Icon.play) { Player.shared.play(paths) }.enabled(has),
            ActionItem("Shuffle", Icon.shuffle) { Player.shared.play(paths, shuffled: true) }.enabled(has),
        ]
        items.append(ActionItem("Play Next", Icon.playNext) { Player.shared.enqueue(paths, next: true) }.enabled(has))
        if place != .page { items.append(submenu("Add To", Icon.addTo, addToMenu(paths, name: playlist.name)).enabled(has)) }
        items.append(.separator())
        items.append(ActionItem("Edit Details…", Icon.edit) { RootViewController.current?.presentAsSheet(PlaylistSheet(editing: playlist)) })
        let choose = ActionItem("Choose Cover…", Icon.picture) {
            panel("Choose", folders: false, files: true, types: [.image], many: false) { urls in
                trying("Couldn’t change the cover") { try Playlists.setCover(playlist, urls.first?.path) }
            }
        }
        items += [playlist.coverPath == nil ? choose : submenu("Cover", Icon.picture, [
            choose, ActionItem("Remove Cover", Icon.remove) { trying("Couldn’t change the cover") { try Playlists.setCover(playlist, nil) } },
        ]), .separator(), submenu("Share", Icon.share, [
            shareItem([URL(fileURLWithPath: playlist.filePath)]),
            submenu("Share Songs", Icon.share, files.isEmpty || files.count > 200 ? [] : [shareItem(files)]).enabled(!files.isEmpty && files.count <= 200),
            ActionItem("Copy Info", Icon.copy) {
                let songs = Library.shared.recent()?.rows(for: paths) ?? []
                copy(([playlist.name] + [playlist.description ?? ""].filter { !$0.isEmpty } + songs.map { info([$0]) }).joined(separator: "\n"))
            },
            ActionItem("Export…", Icon.export) {
                save(playlist.name.replacingOccurrences(of: "/", with: "-") + ".m3u8") { path in trying("Couldn’t export the playlist") { try Playlists.export(playlist, to: path) } }
            },
        ])]
        if !playlist.filePath.isEmpty {
            items.append(ActionItem("Show in Finder", Icon.finder) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: playlist.filePath)]) })
        }
        if isOwn {
            items += [.separator(), ActionItem("Remove Playlist…", Icon.trash) {
                confirm("Remove “\(playlist.name)”?", "The songs in it stay where they are, and so does the playlist’s file.", "Remove") { remove(playlist) }
            }]
        }
        return .brief(items)
    }

    static func remove(_ playlist: Playlist) {
        trying("Couldn’t remove the playlist") {
            try Playlists.remove(playlist)
            if case .playlist(let open) = RootViewController.current?.page, open.filePath == playlist.filePath { RootViewController.current?.go(.playlists) }
            // Its file is still there, and is all it takes to have it back.
            undoable("Remove Playlist", back: {
                trying("Couldn’t bring the playlist back") {
                    try Playlists.importFile(playlist.filePath)
                    try Playlists.rename(playlist, to: playlist.name)
                }
            }, again: { remove(playlist) })
        }
    }
}
