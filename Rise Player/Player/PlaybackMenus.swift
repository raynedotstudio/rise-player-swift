import AppKit

/// What can be done with playback, as submenus that the menu bar and the player's buttons share.
@MainActor
enum PlaybackMenus {
    private static var player: Player { Player.shared }
    private static var isVideo: Bool { player.now?.isVideo ?? false }
    private static var hasMedia: Bool { player.now != nil }

    static func command(_ id: String, _ title: String? = nil) -> NSMenuItem {
        guard let command = Commands.all[id] else { return NSMenuItem.separator() }
        return Shortcuts.tie(ActionItem(title ?? command.title, command.isToggle ? nil : command.symbol, on: command.isOn()) { Commands.run(id) }.enabled(command.isAvailable()), to: id)
    }

    /// Says Show or Hide, by whether it is there.
    private static func showing(_ id: String, _ name: String) -> NSMenuItem {
        guard let command = Commands.all[id] else { return .separator() }
        return ActionItem((command.isOn() ? "Hide " : "Show ") + name, command.symbol) { Commands.run(id) }.enabled(command.isAvailable())
    }

    static func setting(_ title: String, _ key: String) -> NSMenuItem {
        ActionItem(title, on: Settings.shared.bool(key)) { Settings.shared.set(key, !Settings.shared.bool(key)) }
    }

    static func choice(_ title: String, _ key: String, _ value: String) -> NSMenuItem {
        ActionItem(title, on: Settings.shared.string(key) == value) { Settings.shared.set(key, value) }
    }

    // MARK: Order and pace

    static func repeats() -> NSMenuItem {
        let modes: [(String, RepeatMode)] = [("Off", .off), ("All", .all), ("One", .one)]
        return submenu("Repeat", "repeat", modes.map { title, mode in ActionItem(title, on: player.queue.repeats == mode) { player.setRepeat(mode) } })
    }

    /// What pressing the button for it does next.
    static var repeatHint: String {
        switch player.queue.repeats { case .off: "Repeat all"; case .all: "Repeat one song"; case .one: "Turn off repeat" }
    }

    static func speed() -> NSMenuItem {
        let speeds = (try? Core.call("playback.speeds")).flatMap(Core.object) as? [Double] ?? [1]
        var items: [NSMenuItem] = speeds.map { speed in
            ActionItem(speed == 1 ? "Normal" : "\(speed.formatted())×", on: abs(player.speed - speed) < 0.01) { player.choose(speed: speed) }
        }
        items += [ActionItem("Other…", on: !speeds.contains { abs($0 - player.speed) < 0.01 }) { Actions.chooseSpeed() }, .separator(), command("faster"), command("slower"), .separator(),
                  ActionItem("Preserve Pitch", on: Sound.shared.keepsPitch) { Sound.shared.togglePitch() }.enabled(player.engine != nil),
                  setting("Remember Speed", "Player.Speed.Keep")]
        return submenu("Speed", "gauge.with.needle", items)
    }

    static func chapters() -> NSMenuItem {
        let now = player.chapters.lastIndex { $0.timeMs <= Double(player.position) }
        let list = player.chapters.enumerated().map { index, chapter in
            ActionItem("\(chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title)  \(Format.time(Int64(chapter.timeMs)))", on: index == now) { player.seek(to: Int64(chapter.timeMs)) }
        }
        return submenu("Chapters", "list.bullet.rectangle", [command("nextChapter"), command("previousChapter")] + (list.isEmpty ? [] : [.separator()] + list)).enabled(!list.isEmpty)
    }

    // MARK: Sound

    static func equaliser() -> NSMenuItem {
        let sound = Sound.shared
        var items: [NSMenuItem] = [ActionItem("Off", on: !sound.isOn) { sound.setOn(false) }]
        items += Sound.profiles.map { name, title in ActionItem(title, on: sound.profile == name) { sound.choose(name) } }
        items += [ActionItem("Custom", on: sound.profile == Sound.own) { sound.choose(Sound.own) }, .separator(), command("equaliser", "Show Equaliser")]
        return submenu("Equaliser", "slider.vertical.3", items)
    }

    static func devices() -> NSMenuItem {
        let chosen = Settings.shared.string("Player.AudioDevice")
        let found = (player.engine?.devices ?? []).filter { $0.name != "auto" }
        let items = [ActionItem("Follow System", on: chosen.isEmpty || chosen == "auto") { Settings.shared.set("Player.AudioDevice", "") }]
            + found.map { device in ActionItem(device.description, on: device.name == chosen) { Settings.shared.set("Player.AudioDevice", device.name) } }
        return submenu("Output Device", "hifispeaker", items).enabled(player.engine != nil)
    }

    static func boost() -> NSMenuItem {
        let now = Settings.shared.int("Player.Volume.BoostPercent")
        return submenu("Volume Boost", "speaker.plus", [0, 25, 50, 75, 100].map { percent in
            ActionItem(percent == 0 ? "Off" : "\(percent)%", on: now == percent) { Settings.shared.set("Player.Volume.BoostPercent", percent) }
        })
    }

    static func crossfade() -> NSMenuItem {
        let settings = Settings.shared
        let now = settings.bool("Player.Crossfade.Enabled") ? settings.int("Player.Crossfade.Seconds") : 0
        return submenu("Crossfade", "point.topleft.down.to.point.bottomright.curvepath", [0, 1, 2, 3, 5, 8, 12].map { seconds in
            ActionItem(seconds == 0 ? "Off" : Format.count(seconds, "Second"), on: now == seconds) {
                if seconds > 0 { settings.set("Player.Crossfade.Seconds", seconds) }
                settings.set("Player.Crossfade.Enabled", seconds > 0)
            }
        })
    }

    private static func delay(_ title: String, _ kind: Sound.Kind) -> NSMenuItem {
        let now = player.engine == nil ? 0 : Sound.shared.delay(of: kind)
        let state = NSMenuItem(title: abs(now) < 0.0005 ? "In Time" : String(format: "%+.2f Seconds", now), action: nil, keyEquivalent: "").enabled(false)
        return submenu(title, "timer", [state, .separator(), ActionItem("Earlier") { Sound.shared.nudgeDelay(of: kind, by: -0.1) }, ActionItem("Later") { Sound.shared.nudgeDelay(of: kind, by: 0.1) },
                                        ActionItem("A Little Earlier") { Sound.shared.nudgeDelay(of: kind, by: -0.02) }, ActionItem("A Little Later") { Sound.shared.nudgeDelay(of: kind, by: 0.02) },
                                        .separator(), ActionItem("Reset") { Sound.shared.setDelay(of: kind, 0) }.enabled(abs(now) > 0.0005)]).enabled(hasMedia)
    }

    static func audioTracks() -> NSMenuItem {
        let tracks = (hasMedia ? player.engine?.tracks : nil)?.filter { $0.kind == "audio" } ?? []
        let list = tracks.map { track in ActionItem(track.name, on: track.selected) { player.choose(track: track.id, of: "audio") } }
        return submenu("Audio Track", "waveform", list + (list.isEmpty ? [] : [.separator()]) + [ActionItem("Add Audio…") { Actions.addAudio() }]).enabled(hasMedia)
    }

    static func sound() -> NSMenuItem {
        submenu("Sound", "speaker.wave.2", [equaliser(), audioTracks(), delay("Audio Delay", .audio), .separator(), devices(), CastMenu.item, .separator(),
                                           setting("Even Out Volume", "Player.SmartVolume"), crossfade(), boost()])
    }

    // MARK: Video

    static func fit() -> NSMenuItem {
        let picture = Picture.shared
        let fill = ActionItem("Zoom to Fill", on: picture.fills && !picture.stretches) { picture.setFit(fills: true) }
        return submenu("Fit", "arrow.up.left.and.down.right.magnifyingglass", [
            ActionItem("Fit in Window", on: !picture.fills && !picture.stretches) { picture.setFit(fills: false) },
            Shortcuts.tie(fill, to: "zoom"),
            ActionItem("Stretch", on: picture.stretches) { picture.setStretches() },
        ])
    }

    static func shape() -> NSMenuItem {
        let picture = Picture.shared
        let isKnown = Picture.shapes.contains { $0.value == picture.shape }
        return submenu("Aspect Ratio", "aspectratio", Picture.shapes.map { shape in ActionItem(shape.title, on: picture.shape == shape.value) { picture.setShape(shape.value) } }
            + [.separator(), ActionItem("Custom…", on: !isKnown) { Actions.shapeVideo() }])
    }

    static func sphere() -> NSMenuItem {
        let look = LookAround.shared
        let views = ["lookLeft", "lookRight", "lookUp", "lookDown", "lookCloser", "lookWider", "resetView"].map { command($0) }
        return submenu("360° View", "rotate.3d", [ActionItem("Off", on: look.layout == nil) { look.choose(nil) }]
            + LookAround.layouts.map { id, title in ActionItem(title, on: look.layout == id) { look.choose(id) } } + [.separator()] + views)
    }

    /// The sizes an online video comes in.
    static func quality() -> NSMenuItem? {
        guard let engine = player.engine, hasMedia, let online = engine.call("online") as? JSON, let offered = online["qualities"] as? [JSON], !offered.isEmpty else { return nil }
        let isAutomatic = engine.call("isQualityAutomatic") as? Bool ?? true
        let playing = online["playing"] as? Int
        let screen = NSScreen.main.map { $0.convertRectToBacking($0.frame).size } ?? .zero
        let limit = (try? Core.call("playback.lineLimit", ["quality": Settings.shared.string("Player.Stream.Quality"), "screenWidth": Int(screen.width), "screenHeight": Int(screen.height)])).flatMap(Core.object) ?? JSON()
        let choose = { (quality: Any) in _ = engine.call("chooseQuality", ["quality": quality, "limit": limit]) }
        return submenu("Quality", "sparkles.tv", [ActionItem("Automatic", on: isAutomatic) { choose(NSNull()) }, .separator()] + offered.map { quality in
            let track = quality["track"] as? Int ?? 0
            return ActionItem(quality["name"] as? String ?? "", on: !isAutomatic && track == playing) { choose(["track": track, "lines": quality["lines"] ?? 0]) }
        })
    }

    /// What the online video that plays is shown at, such as 1080p.
    static var qualityName: String? {
        guard let online = player.engine?.call("online") as? JSON, let playing = online["playing"] as? Int, let offered = online["qualities"] as? [JSON] else { return nil }
        return offered.first { $0["track"] as? Int == playing }?["name"] as? String
    }

    /// Editions of a file, and the films and extras of a disc.
    static func versions() -> NSMenuItem? {
        guard let engine = player.engine, hasMedia else { return nil }
        let disc = DiscControls.shared.menu
        if !disc.isEmpty { return submenu("Disc", "opticaldisc", disc) }
        guard let text = engine.call("get", ["name": "edition-list"]) as? String, let list = Core.object(Data(text.utf8)) as? [JSON], list.count > 1 else { return nil }
        let now = (engine.call("get", ["name": "current-edition"]) as? String).flatMap(Int.init)
        return submenu("Edition", "film.stack", list.enumerated().map { index, edition in
            let id = edition["id"] as? Int ?? index
            return ActionItem(edition["title"] as? String ?? "Edition \(index + 1)", on: id == now) { engine.call("set", ["name": "edition", "value": "\(id)"]) }
        })
    }

    private static func videoParts() -> (usual: [NSMenuItem], frames: [NSMenuItem], picture: [NSMenuItem], loop: [NSMenuItem]) {
        let picture = Picture.shared
        let loop = picture.loop == nil ? "Set Loop Start" : picture.loop?.to == nil ? "Set Loop End" : "Set a New Loop"
        return ([quality(), fit(), shape(), command("rotate"), sphere(), versions(), command("skipIntro")].compactMap { $0 },
                [command("nextFrame"), command("previousFrame")],
                [ActionItem("Deinterlace", on: picture.deinterlaces) { picture.setDeinterlaces(!picture.deinterlaces) },
                 ActionItem("Smooth Colour Steps", on: picture.debands) { picture.setDebands(!picture.debands) }],
                [ActionItem(loop, "repeat.circle") {
                    if picture.loop?.to != nil { picture.clearLoop() }
                    picture.markLoop()
                }.enabled(hasMedia), ActionItem("Clear Loop", "xmark.circle") { picture.clearLoop() }.enabled(picture.loop != nil)])
    }

    /// All of it, for the menu bar.
    static func video() -> NSMenuItem {
        let parts = videoParts()
        let items = [command("videoAdjustments", "Show Video Adjustments")] + parts.usual + [.separator()] + parts.frames + [.separator()] + parts.picture
            + [.separator(), command("snapshot"), command("copySnapshot")]
        if !isVideo { items.forEach { $0.isEnabled = false } }
        return submenu("Video", "film", items + [.separator()] + parts.loop)
    }

    /// The same with what is seldom wanted in a menu of its own.
    private static func shortVideo() -> NSMenuItem {
        let parts = videoParts()
        return submenu("Video", "film", parts.usual + [showing("videoAdjustments", "Video Adjustments"), .separator(), command("snapshot"),
                                                       submenu("More", Icon.more, [command("copySnapshot"), .separator()] + parts.frames + [.separator()] + parts.loop + [.separator()] + parts.picture)])
    }

    static func subtitles() -> NSMenuItem {
        let tracks = (hasMedia ? player.engine?.tracks : nil)?.filter { $0.kind.hasPrefix("subtitle") } ?? []
        func choices(_ of: String, _ chosen: (Track) -> Bool) -> [NSMenuItem] {
            [ActionItem("Off", on: !tracks.contains(where: chosen)) { player.choose(track: nil, of: of) }]
                + tracks.map { track in ActionItem(track.name, on: chosen(track)) { player.choose(track: track.id, of: of) } }
        }
        let size = Settings.shared.int("Subtitle.FontSize")
        let resize = { (by: Int) in Settings.shared.set("Subtitle.FontSize", min(max(size + by, 20), 120)) }
        return submenu("Subtitles", "captions.bubble", choices("subtitles") { $0.selected && !$0.secondary } + [
            .separator(), submenu("Second Subtitles", nil, choices("secondSubtitles") { $0.secondary }).enabled(tracks.count > 1), delay("Subtitle Delay", .subtitles),
            submenu("Size", "textformat.size", [ActionItem("Larger") { resize(5) }.enabled(size < 120), ActionItem("Smaller") { resize(-5) }.enabled(size > 20), .separator(), ActionItem("Default Size") { Settings.shared.set("Subtitle.FontSize", 55) }]),
            .separator(), ActionItem("Add Subtitles…", "plus") { Actions.addSubtitles() },
        ] + (Commands.all["findSubtitles"] == nil ? [] : [command("findSubtitles")])).enabled(isVideo)
    }

    // MARK: Queue, lyrics and looks

    static func sorts() -> NSMenuItem {
        submenu("Sort Up Next", "arrow.up.arrow.down", QueueSort.allCases.map { sort in ActionItem(sort.title) { player.sortUpNext(by: sort) } }
            + [.separator(), ActionItem("Reverse the Order") { player.arrangeUpNext("reverseUpNext") }, ActionItem("Shuffle Once") { player.arrangeUpNext("mixUpNext", ["seed": Int.random(in: 0 ... Int(Int32.max))]) }])
            .enabled(player.queue.upNext.count > 1)
    }

    static func queueEdits() -> [NSMenuItem] {
        let queue = player.queue
        return [ActionItem("Add Files…", Icon.new) { addFiles() }, ActionItem("Save as Playlist…", Icon.playlist) { Actions.saveQueue() }.enabled(!queue.files.isEmpty),
                ActionItem("Remove Duplicates", "rectangle.stack.badge.minus") { player.removeDuplicates() }.enabled(queue.files.count > 1),
                ActionItem("Clear History", Icon.forget) { player.clearPlayed() }.enabled(!queue.played.isEmpty),
                ActionItem("Clear Up Next", Icon.trash) { player.clearUpNext() }.enabled(!queue.upNext.isEmpty)]
    }

    /// Files and folders that are chosen, at the end of the queue.
    static func addFiles() {
        Actions.panel("Add", folders: true, files: true) { urls in
            let paths = (try? Core.call("media.droppedToQueue", ["paths": urls.map(\.path)])).flatMap(Core.object) as? [String] ?? []
            guard !paths.isEmpty else { return Notices.show("Nothing to add", "There’s nothing in there that plays.", symbol: "music.note") }
            player.insert(paths, before: nil)
        }
    }

    static func queue() -> NSMenuItem {
        submenu("Queue", "list.bullet", [command("stopAfter"), sorts(), .separator()] + queueEdits()
            + (Commands.all["smartQueue"] == nil ? [] : [.separator(), command("smartQueue")]))
    }

    static func lyricsFrom() -> NSMenuItem {
        submenu("Look for Lyrics In", "magnifyingglass", LyricsFinder.Service.allCases.map { service in ActionItem(service.title) { SongLyrics.shared.choose(service) } }).enabled(hasMedia && !isVideo)
    }

    static func lyricsActions() -> [NSMenuItem] {
        let lyrics = SongLyrics.shared
        let has = lyrics.sheet != nil, can = hasMedia && !isVideo
        return [ActionItem("Search Again", "arrow.clockwise") { lyrics.searchAgain() }.enabled(can), lyricsFrom(), .separator(),
                ActionItem("Open Lyrics File…", "folder") { Actions.openLyrics() }.enabled(can), ActionItem("Save Lyrics As…", "square.and.arrow.down") { Actions.saveLyrics() }.enabled(lyrics.canKeep),
                ActionItem("Save Lyrics in Song", "music.note") { lyrics.embed() }.enabled(lyrics.canEmbed), ActionItem("Copy All Lyrics", Icon.copy) { lyrics.copy() }.enabled(has)]
    }

    /// How they look, for whoever has them open.
    static func lyricsText() -> NSMenuItem {
        let lyrics = SongLyrics.shared
        let family = lyrics.settings["fontFamily"] as? String ?? ""
        func pick(_ title: String, _ key: String, _ all: [(String, Any)]) -> NSMenuItem {
            submenu(title, nil, all.map { name, value in ActionItem(name, on: (lyrics.settings[key] as? NSObject) == (value as? NSObject)) { lyrics.change([key: value]) } })
        }
        let byWord = lyrics.settings["wordSync"] as? Bool ?? true
        /// To ask for these has the system read every font there is.
        func later(_ title: String, _ make: @escaping () -> NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = LaterMenu { let made = make(), items = made.items; made.removeAllItems(); return items }
            return item
        }
        return submenu("Text", "textformat.size", [
            later("Font") { pick("Font", "fontFamily", [("Default", "")] + Fonts.families.map { ($0, $0) }).submenu! },
            pick("Size", "fontSize", [16, 20, 24, 28, 32, 40].map { ("\($0)", $0) }),
            later("Weight") {
                let weights = Fonts.weights(family).map(\.0)
                return pick("Weight", "fontWeight", (weights.isEmpty ? ["Light", "Normal", "Medium", "SemiBold", "Bold"] : weights).map { ($0, $0) }).submenu!
            },
            pick("Alignment", "textAlignment", [("Left", "Left"), ("Centre", "Center"), ("Right", "Right")]),
            ActionItem("Highlight Word by Word", on: byWord) { lyrics.change(["wordSync": !byWord]) }, .separator(),
            ActionItem("Reset Text") {
                SettingsStore.reset(["fontFamily", "fontSize", "fontWeight", "textAlignment", "lineSpacing", "wordSync", "fadeInactiveLines", "showCredits"].map { "lyrics:" + $0 })
            },
        ])
    }

    /// The settings of what is on screen.
    static func customise() -> NSMenuItem {
        submenu("Customise", "slider.horizontal.3", [ActionItem("Visualiser…") { SettingsWindow.show(.visualiser) }, ActionItem("Now Playing…") { SettingsWindow.show(.nowPlaying) },
                                                     ActionItem("Playback Buttons…") { Commands.run("customise") }])
    }

    /// The menu bar shows and hides them from its View menu.
    static func lyrics(shows: Bool = true) -> NSMenuItem {
        let lyrics = SongLyrics.shared
        let offset = Int(lyrics.offset)
        return submenu("Lyrics", "quote.bubble", (shows ? [showing("lyrics", "Lyrics"), .separator()] : []) + lyricsActions() + [.separator(), lyricsText(),
            submenu("Timing", "timer", [NSMenuItem(title: offset == 0 ? "In Time" : "\(offset > 0 ? "+" : "")\(offset) ms", action: nil, keyEquivalent: "").enabled(false), .separator(),
                                        ActionItem("Earlier") { lyrics.nudge(100) }, ActionItem("Later") { lyrics.nudge(-100) }, .separator(), ActionItem("Reset") { lyrics.nudge(-lyrics.offset) }.enabled(offset != 0)]).enabled(lyrics.sheet != nil)])
    }

    static func visualiser() -> NSMenuItem {
        submenu("Visualiser", "waveform.path.ecg.rectangle", [command("visualiser"), command("visualisers"), .separator(),
            submenu("Glow Around Cover", "sun.max", [choice("Off", "Look.Glow", "Off"), choice("Steady", "Look.Glow", "Steady"),
                                                     ActionItem("Moves with the Beat", on: Settings.shared.string("Look.Glow") == "Beat" && Hearing.isWanted) { Hearing.want(); Settings.shared.set("Look.Glow", "Beat") }])])
    }

    /// Everything after the plain controls in the menu bar's Playback menu.
    static func all() -> [NSMenuItem] {
        [command("shuffle"), repeats(), speed(), chapters(), .separator(), sound(), video(), subtitles(), .separator(), queue(), lyrics(shows: false), visualiser()]
    }

    /// For the bar and the page of what plays: only what applies to it, in a few groups. `hidden` are the controls that have no
    /// button to press there.
    static func short(_ hidden: Set<TransportControl> = []) -> NSMenu {
        guard let now = player.now else { return NSMenu() }
        let steps = [TransportControl.skipBack, .previous, .next, .skipForward].filter(hidden.contains).map { command($0.command) }
        var order = [speed(), repeats(), command("shuffle")]
        if !player.chapters.isEmpty { order.append(chapters()) }
        let left = hidden.contains(.time) ? [setting("Show Time Left", "Player.TimeRemaining")] : []
        var items: [NSMenuItem] = [submenu("Playback", "playpause", steps + [.separator()] + order + [.separator(), command("stopAfter")] + left + [.separator(), command("stop")]), sound()]
        items += now.isVideo ? [shortVideo(), subtitles()] : [lyrics(), visualiser()]
        if hidden.contains(.queue) { items.append(showing("queue", "Queue")) }
        items.append(.separator())
        if hidden.contains(.compactOverlay) { items.append(showing("compactOverlay", "Pop-Out Player")) }
        if hidden.contains(.fullScreen), let full = Commands.all["fullScreen"] { items.append(ActionItem(full.isOn() ? "Exit Full Screen" : "Enter Full Screen", full.symbol) { full.run() }) }
        let song = (Library.shared.recent()?.rows(for: [now.path]) ?? []).prefix(1).map { $0 }
        items += [.separator(), submenu("Add To", Icon.addTo, Actions.addToMenu([now.path]))] + Actions.favouriteItems(song)
            + [song.isEmpty ? command("share") : submenu("Share", Icon.share, Actions.shareItems(song)), .separator()] + (song.first.map(Actions.goingItems) ?? []) + [.separator(),
                  submenu("More", Icon.more, (song.isEmpty ? [] : Actions.moreItems(song).filter { $0.title != "Show in Finder" } + [.separator()]) + [command("mediaInformation"), command("openFileLocation"), .separator(), submenu("Open", "folder", TransportRow.openings()), customise(), command("settings"),
                                              .separator(), command("console")])]
        return .brief(items)
    }
}

/// The Playback menu of the menu bar. Its items with keys stay the same, and the rest is made as it opens.
@MainActor
final class PlaybackMenu: NSObject, NSMenuDelegate {
    static let shared = PlaybackMenu()
    var fixed: [NSMenuItem] = []

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for case let item as ActionItem in fixed { item.isEnabled = item.validateMenuItem(item) }
        (fixed + PlaybackMenus.all() + Menus.items(.playback)).forEach(menu.addItem)
    }
}
