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
        var items: [NSMenuItem] = [ActionItem("Queue", "text.badge.plus") { Player.shared.enqueue(paths, next: false) }]
        if canKeep {
            items += [.separator(), ActionItem("New Playlist…", "plus") { newPlaylist(paths, name: name) }]
                + playlists.map { playlist in ActionItem(playlist.name, "music.note.list") { add(paths, to: playlist) } }
        }
        items.first?.isEnabled = !paths.isEmpty
        return items
    }

    /// What can be done with some songs, an album or an artist.
    static func menu(_ entries: [Entry], play: @escaping () -> Void, extra: [NSMenuItem] = [], recent: Bool = false) -> NSMenu {
        let paths = entries.flatMap(\.paths)
        let one = entries.count == 1 ? entries.first : nil
        let isPerson = one?.isPerson ?? false
        var items: [NSMenuItem] = [ActionItem("Play", "play", handler: play)]
        if let one, let elsewhere = one.elsewhere, !elsewhere.isEmpty { items.append(submenu("Play From", "arrow.triangle.branch", playFrom(one, elsewhere))) }
        if paths.count > 1 { items.append(ActionItem("Shuffle", "shuffle") { Player.shared.play(paths, shuffled: true) }) }
        items += [
            .separator(),
            ActionItem("Play Next", "text.line.first.and.arrowtriangle.forward") { Player.shared.enqueue(paths, next: true) },
            submenu("Add To", "plus", addToMenu(paths, name: one.map(\.title))),
        ]
        items += favouriteItems(entries)
        items += shareItems(entries)
        if let one, !one.isVideo, !isPerson {
            items.append(.separator())
            if !one.album.isEmpty, !one.isAlbum { items.append(ActionItem("Go to Album", "square.stack") { openAlbum(of: one) }) }
            let artists = (Library.shared.recent()?.artists(of: one) ?? []).filter { !$0.isEmpty }
            if artists.count == 1, let artist = artists.first {
                items.append(ActionItem("Go to Artist", "music.microphone") { openArtist(artist) })
            } else if !artists.isEmpty {
                items.append(submenu("Go to Artist", "music.microphone", artists.prefix(12).map { artist in ActionItem(artist) { openArtist(artist) } }))
            }
        }
        items += extra
        let files = paths.filter { Core.source(of: $0).actions & CanDo.showInFolder != 0 }
        if !files.isEmpty {
            items += [.separator(), ActionItem("Show in Finder", "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(files.prefix(50).map { URL(fileURLWithPath: $0) })
            }]
            if let first = files.first, files.count <= 20 { items.append(submenu("Open With", "arrow.up.forward.app", openWith(files, first))) }
        }
        items += Menus.items(for: entries)
        items += removeItems(entries, recent: recent)
        return NSMenu(items)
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

    private static func favouriteItems(_ entries: [Entry]) -> [NSMenuItem] {
        let songs = entries.filter { !$0.isVideo }
        let paths = songs.flatMap(\.paths)
        guard !paths.isEmpty else { return [] }
        let known = Set(Playlists.favouritePaths().map { $0.lowercased() })
        let isIn = paths.allSatisfy { known.contains($0.lowercased()) }
        var items: [NSMenuItem] = [.separator(), isIn
            ? ActionItem("Remove from Favourites", "star.slash") { favourite(paths, false) }
            : ActionItem("Add to Favourites", "star") { favourite(paths, true) }]
        guard (try? Core.call("media.canSuggest", ["paths": paths])).flatMap(Core.object) as? Bool == true, songs.count <= 200 else { return items }
        let named = songs.flatMap { song in song.paths.map { ["path": $0, "title": song.title, "artist": song.artist] } }
        let said = Settings.shared.call("suggestions.saidOf", ["songs": named]) as? String
        for (title, name, value) in [("Suggest Less", "hand.thumbsdown", "less"), ("Never Suggest", "nosign", "never")] {
            items.append(ActionItem(title, name, on: said == value) {
                _ = Settings.shared.call("suggestions.set", ["songs": named, "suggest": said == value ? "normally" : value])
            })
        }
        return items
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

    private static func shareItems(_ entries: [Entry]) -> [NSMenuItem] {
        let paths = entries.flatMap(\.paths)
        let links = paths.prefix(20).compactMap { (try? Core.call("media.publicLink", ["path": $0])).flatMap(Core.object) as? String }.compactMap(URL.init)
        let files = paths.filter { !$0.contains("://") }.map { URL(fileURLWithPath: $0) }
        let what: [Any] = files.isEmpty ? links : files.count <= 200 ? files : []
        var items: [NSMenuItem] = [.separator()]
        if !what.isEmpty {
            let share = NSSharingServicePicker(items: what).standardShareMenuItem
            share.image = symbol("square.and.arrow.up", 13)
            items.append(share)
        }
        items.append(ActionItem("Copy Info", "doc.on.doc") { copy(info(entries)) })
        if let link = links.first, links.count == 1 { items.append(ActionItem("Copy Link", "link") { copy(link.absoluteString) }) }
        return items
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

    private static func removeItems(_ entries: [Entry], recent: Bool) -> [NSMenuItem] {
        let paths = entries.flatMap(\.paths)
        let actions = paths.prefix(200).map { Core.source(of: $0).actions }
        var items: [NSMenuItem] = []
        if recent { items.append(ActionItem("Remove from Recently Played", "clock.badge.xmark") { paths.forEach { Settings.shared.forgetRecent($0) } }) }
        if actions.allSatisfy({ $0 & CanDo.hide != 0 }), entries.contains(where: { $0.isLocal }) {
            items.append(ActionItem("Hide from Library", "eye.slash") { hide(paths) })
        }
        let files = paths.filter { Core.source(of: $0).actions & CanDo.delete != 0 }
        if !files.isEmpty { items.append(ActionItem("Move to Trash…", "trash") { trash(files) }) }
        return items.isEmpty ? [] : [.separator()] + items
    }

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

    static func openAlbum(of song: Entry) {
        guard let path = song.paths.first else { return }
        Task {
            let album = await Library.shared.ask { $0.album(of: path, title: song.album, artist: song.artist) }
            if let album, let album {
                RootViewController.current?.go(.album(album))
            } else {
                Notices.show("This album isn’t in your library", song.album, symbol: "square.stack")
            }
        }
    }

    static func openArtist(_ name: String) {
        Task {
            // However the song writes the name, the page is that of the artist in the library.
            let known = await Library.shared.ask { $0.person(name)?.title } ?? nil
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
            for url in urls { trying("Couldn’t import the playlist") { try Playlists.importFile(url.path) } }
        }
    }

    static func menu(for playlist: Playlist) -> NSMenu {
        let paths = Playlists.entries(playlist)
        let isFavourites = Playlists.isFavourites(playlist)
        var items: [NSMenuItem] = [
            ActionItem("Play", "play") { Player.shared.play(paths) },
            ActionItem("Shuffle", "shuffle") { Player.shared.play(paths, shuffled: true) }, .separator(),
            ActionItem("Play Next", "text.line.first.and.arrowtriangle.forward") { Player.shared.enqueue(paths, next: true) },
            submenu("Add To", "plus", addToMenu(paths, name: playlist.name)), .separator(),
        ]
        for item in items.prefix(4) { item.isEnabled = !paths.isEmpty }
        let share = NSSharingServicePicker(items: [URL(fileURLWithPath: playlist.filePath)]).standardShareMenuItem
        share.image = symbol("square.and.arrow.up", 13)
        items += [
            share,
            ActionItem("Copy Info", "doc.on.doc") {
                let songs = Library.shared.recent()?.rows(for: paths) ?? []
                copy(([playlist.name] + songs.map { info([$0]) }).joined(separator: "\n"))
            },
            ActionItem("Export…", "arrow.up.doc") {
                save(playlist.name.replacingOccurrences(of: "/", with: "-") + ".m3u8") { path in trying("Couldn’t export the playlist") { try Playlists.export(playlist, to: path) } }
            },
            .separator(),
        ]
        if !isFavourites { items.append(ActionItem("Edit Details…", "pencil") { RootViewController.current?.presentAsSheet(PlaylistSheet(editing: playlist)) }) }
        items.append(ActionItem("Choose Cover…", "photo") {
            panel("Choose", folders: false, files: true, types: [.image], many: false) { urls in
                trying("Couldn’t change the cover") { try Playlists.setCover(playlist, urls.first?.path) }
            }
        })
        if playlist.coverPath != nil {
            items.append(ActionItem("Remove Cover", "minus.circle") { trying("Couldn’t change the cover") { try Playlists.setCover(playlist, nil) } })
        }
        if !playlist.filePath.isEmpty {
            items.append(ActionItem("Show in Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: playlist.filePath)]) })
        }
        if !isFavourites {
            items += [.separator(), ActionItem("Remove Playlist…", "trash") {
                confirm("Remove “\(playlist.name)”?", "The songs in it stay where they are, and so does the playlist’s file.", "Remove") { remove(playlist) }
            }]
        }
        return NSMenu(items)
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
