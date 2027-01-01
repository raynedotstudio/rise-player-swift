import AppKit

/// The panes, in the order of the tabs, and the pages that open from a row in one of them, with everything the
/// listener can choose.
@MainActor
enum SettingsPane: String, CaseIterable {
    case general, playback, library, personalise, components, about
    case notifications, behaviour, subtitles, onlineInfo, storage, colours, sidebar, lists, nowPlaying, visualiser, lyrics, popOut

    /// As it was kept, perhaps by a version that had other panes.
    init?(kept name: String) {
        let old: [String: SettingsPane] = ["appearance": .personalise, "controls": .playback, "video": .playback, "online": .playback, "extensions": .components]
        guard let found = SettingsPane(rawValue: name) ?? old[name] else { return nil }
        self = found
    }

    /// The pane with the row that opens this one. Those with a tab have none.
    var parent: SettingsPane? {
        switch self {
        case .general, .playback, .library, .personalise, .components, .about: nil
        case .notifications: .general
        case .behaviour, .subtitles: .playback
        case .onlineInfo, .storage: .library
        case .colours, .sidebar, .lists, .nowPlaying, .visualiser, .lyrics, .popOut: .personalise
        }
    }

    var title: String {
        switch self {
        case .general: "General"
        case .playback: "Playback"
        case .library: "Library"
        case .personalise: "Personalise"
        case .components: "Components"
        case .about: "About"
        case .notifications: "Notifications"
        case .behaviour: "Skipping, Volume and Speed"
        case .subtitles: "Subtitles"
        case .onlineInfo: "Artwork and Info"
        case .storage: "Storage"
        case .colours: "Artwork Colours"
        case .sidebar: "Sidebar"
        case .lists: "Covers and Lists"
        case .nowPlaying: "Now Playing"
        case .visualiser: "Visualiser"
        case .lyrics: "Lyrics"
        case .popOut: "Pop-Out Player"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .playback: "play.circle"
        case .library: "books.vertical"
        case .personalise: "paintbrush"
        case .components: "puzzlepiece.extension"
        case .about: "info.circle"
        case .notifications: "bell"
        case .behaviour: "goforward"
        case .subtitles: "captions.bubble"
        case .onlineInfo: "person.text.rectangle"
        case .storage: "internaldrive"
        case .colours: "paintpalette"
        case .sidebar: "sidebar.left"
        case .lists: "square.grid.2x2"
        case .nowPlaying: "music.note"
        case .visualiser: "waveform.path.ecg"
        case .lyrics: "quote.bubble"
        case .popOut: "pip"
        }
    }

    /// Where it is, for a setting that was searched for.
    var path: String { parent.map { "\($0.title) › \(title)" } ?? title }

    /// Those with a tab.
    static var shown: [SettingsPane] { allCases.filter { $0.parent == nil } }
    /// The pages that open from its rows.
    var pages: [SettingsPane] { Self.allCases.filter { $0.parent == self } }

    /// The one that has a row: itself, or a page of it.
    func holding(_ row: String) -> SettingsPane {
        let has = { (pane: SettingsPane) in pane.groups().contains { $0.title == row || $0.rows.contains { $0.title == row } } }
        return has(self) ? self : pages.first(where: has) ?? self
    }

    func groups() -> [SettingsGroup] {
        switch self {
        case .general: Self.generalGroups
        case .playback: Self.controlsGroups + Self.soundGroups + Self.videoGroups + Self.onlineGroups
        case .library: LibrarySettings.groups + Self.serviceGroups
        case .personalise: Self.personaliseGroups
        case .components: CoreSettings.groups
        case .about: AboutSettings.groups
        case .notifications: Self.notificationGroups
        case .behaviour: Self.behaviourGroups
        case .subtitles: Self.subtitleGroups
        case .onlineInfo: Self.onlineInfoGroups
        case .storage: LibrarySettings.storage
        case .colours: Self.colourGroups
        case .sidebar: Self.sidebarGroups
        case .lists: Self.listsGroups
        case .nowPlaying: Self.nowPlayingGroups
        case .visualiser: VisualiserSettings.groups
        case .lyrics: Self.lyricsGroups
        case .popOut: Self.popOutGroups
        }
    }

    // MARK: General

    private static var generalGroups: [SettingsGroup] {
        [SettingsGroup("Startup", [
            .toggle("Player.StartInContentHub", "Open the library at startup", "When off, Rise Player opens to the player"),
            .choice("Hub.StartPage", "First page", [("home", "Home"), ("last", "Last one open"), ("search", "Search")]
                + (Places.explore == nil ? [] : [("explore", "Explore")])
                + [("songs", "Songs"), ("albums", "Albums"), ("artists", "Artists"), ("playlists", "Playlists"), ("videos", "Videos")])
                .when("Player.StartInContentHub"),
            .choice("Window.OpenAs", "Window size", [("Last", "Same as last time"), ("Default", "Default size"), ("Maximised", "Maximised")]),
        ]), SettingsGroup("Window", [
            .toggle("Window.OnTop", "Always on top"),
            .toggle("Window.SongInTitle", "Show the song in the window title", "Also shows in the Dock’s and Window menus"),
        ]), SettingsGroup("App", DefaultPlayer.rows + [
            .choice("App.Performance", "Memory use", "Low also turns off animated covers. High opens pages faster",
                    [("Auto", "Automatic"), ("Aggressive", "Low"), ("Balanced", "Medium"), ("Maximum", "High")]),
            .page(.notifications, "Position and timing"),
        ]), LibrarySettings.history, SettingsGroup("Reset", [
            .button("Reset all settings", "Your library, accounts and history are kept", "Reset All…", isDestructive: true) { _ in SettingsReset.askAll() },
        ])]
    }

    private static var notificationGroups: [SettingsGroup] {
        [SettingsGroup("", [
            .choice("Player.NoticeAtBottom", "Position", at: [("Top", false), ("Bottom", true)]),
            .slider("Player.NoticeTimeoutSeconds", "Hide after", "Errors stay until you close them", 0...60) { $0 == 0 ? "Never" : seconds($0) },
            .toggle("Library.ReadingNotice", "Streaming library progress", "While your Apple Music or Spotify library loads"),
        ])]
    }

    // MARK: Looks

    private static var personaliseGroups: [SettingsGroup] {
        [SettingsGroup("Theme", [
            .choice("App.Theme", "App theme", [("Default", "Use system setting"), ("Light", "Light"), ("Dark", "Dark")]),
            .toggle("Player.AdaptiveAppTheme", "Match artwork on album and artist pages", "Switches to light or dark to suit the cover"),
            accent,
            .choice("Hub.Material", "Window background", [("Mica", "Solid"), ("Tabbed", "Tinted by the desktop"), ("Acrylic", "Translucent")]),
            .slider("Hub.Acrylic.Opacity", "Opacity", 0...100, step: 5) { "\($0)%" }.when { SettingsStore.string("Hub.Material") == "Acrylic" },
            .page(.colours, "Tint pages and controls to match the cover"),
        ]), SettingsGroup("Interface", [
            .page(.sidebar, "Arrange its pages and groups"),
            .page(.lists, "Corners, row height and columns"),
            .choice("Hub.TitleIcon", "Page title icon", "Shown to the left of the title at the top of a page", [("None", "None"), ("Regular", "Regular"), ("Colourful", "Colourful")]),
            .choice("Hub.ButtonsBesideTitle", "Buttons beside the page title", "Automatic moves Shuffle, Play All, Sort and the like beside the title once you scroll down",
                    [("Automatic", "Automatic"), ("Never", "Never"), ("Always", "Always")]),
            .font("App.Font", "Font", usual: "Default"),
            .button("Restart to use the new font", "Restart Now") { _ in Restart.now() }.shown { Typeface.needsRestart },
            .toggle("Look.Animations", "Animations", "Always off while macOS reduces motion"),
        ]), SettingsGroup("Player", [
            .page(.nowPlaying, "Cover and controls"),
            .page(.visualiser, "Choose, download and adjust visualisers"),
            .button("Playback buttons", "Choose which buttons to show, and where", "Customise…") { _ in ControlsEditor.show() },
            .page(.lyrics, "Sources, font and timing"),
            .page(.popOut, "Size, position and buttons"),
        ])]
    }

    private static var colourGroups: [SettingsGroup] {
        let hasTint = { SettingsStore.bool("Look.Tint") }
        return [SettingsGroup("Colour", [
            .toggle("Look.Tint", "Use colours from artwork"),
            .choice("Look.TintColour", "Strength", [("Soft", "Subtle"), ("Normal", "Normal"), ("Vivid", "Vivid")]).when(hasTint),
            .toggle("Look.HeaderArt", "Blurred artwork at the top of pages"),
        ]), SettingsGroup("Where it shows", [
            .toggle("Hub.WindowGlaze.Enabled", "Window", "Matches the page you have open").when(hasTint),
            .slider("Hub.WindowGlaze.Opacity", "Window colour strength", 0...75, step: 5) { "\($0)%" }.when(hasTint).when("Hub.WindowGlaze.Enabled"),
            .toggle("Look.AlbumTint", "Album pages").when(hasTint),
            .toggle("Look.ArtistTint", "Artist pages").when(hasTint),
            .toggle("Look.PlaylistTint", "Playlist pages").when(hasTint),
            .toggle("Look.PlayingTint", "Now playing").when(hasTint),
            .toggle("Look.BarTint", "Playback bar").when(hasTint),
            .toggle("Look.VideoTint", "Playback bar during videos").when(hasTint),
            .toggle("Look.SidebarTint", "Queue and lyrics").when(hasTint),
            .toggle("Look.PopOutTint", "Queue and lyrics in the pop-out player").when(hasTint),
        ])]
    }

    /// Three that follow something, or a colour of the listener's own.
    private static var accent: SettingsRow {
        let key = "Player.AccentColour"
        let choices = [("Adaptive", "Automatic"), ("AlbumArt", "Album art"), ("System", "macOS accent colour"), ("Custom", "Custom")]
        return SettingsRow(title: "Accent colour", keys: [key], words: choices.map(\.1).joined(separator: " ")) {
            let well = NSColorWell(style: .default)
            well.supportsAlpha = false
            well.size(44, 24)
            well.setAccessibilityLabel("Custom colour")
            well.act { [unowned well] in Settings.shared.set(key, well.color.hex) }
            let popUp = NSPopUpButton()
            popUp.fill(choices)
            popUp.setAccessibilityLabel("Accent colour")
            popUp.act { [unowned popUp] in
                let chosen = popUp.selectedItem?.representedObject as? String ?? "Adaptive"
                Settings.shared.set(key, chosen == "Custom" ? Theme.accent.hex : chosen)
            }
            return (stack(.horizontal, 8, [well, popUp]), {
                let now = Settings.shared.string(key)
                let own = NSColor(hex: now)
                well.isHidden = own == nil
                if let own, well.color.hex != own.hex { well.color = own }
                popUp.selectItem(at: own != nil ? 3 : choices.firstIndex { $0.0 == now } ?? 0)
            })
        }
    }

    private static var sidebarGroups: [SettingsGroup] {
        [SettingsGroup("", [
            sidebarPages,
            .toggle("Hub.PlaylistsInPane", "Show playlists"),
            .toggle("Hub.ColourfulIcons", "Colourful icons"),
        ])]
    }

    private static var listsGroups: [SettingsGroup] {
        [SettingsGroup("Covers", [
            .choice("Look.CoverCorners", "Cover corners", [("Square", "Square"), ("Slight", "Slightly rounded"), ("Round", "Rounded"), ("Rounder", "Very rounded")]),
            .choice("Look.ArtistShape", "Artist pictures", [("Round", "Circle"), ("Square", "Same as covers")]),
            .toggle("Look.ServiceLogos", "Streaming service logos"),
        ]), SettingsGroup("Song lists", [
            .choice("Look.RowHeight", "Row height", [("Compact", "Compact"), ("Normal", "Normal"), ("Roomy", "Tall")]),
            .toggle("Look.ShadeRows", "Shade every other row"),
            .toggle("Look.RowCovers", "Covers"), .toggle("Look.RowArtist", "Artist"), .toggle("Look.RowAlbum", "Album"),
            .toggle("Look.RowGenre", "Genre"), .toggle("Look.RowYear", "Release year"), .toggle("Look.RowLength", "Length"),
        ]), SettingsGroup("Browsing", [
            .toggle("Hub.DoubleClickPlays", "Double-click to play a song"),
            .toggle("Hub.RememberViews", "Remember how I sort each page", "Also grouping, layout and card size"),
        ])]
    }

    /// Over this window, for the main one may be behind it.
    private static var sidebarPages: SettingsRow {
        var row = SettingsRow.button("Pages and groups", "Arrange, rename and hide them", "Customise…") { button in
            button.window?.contentViewController?.presentAsSheet(CustomiseSidebar())
        }
        row.keys = [SidebarLayout.key]
        return row
    }

    private static var nowPlayingGroups: [SettingsGroup] {
        [SettingsGroup("Song and cover", [
            .choice("Look.PlayingCover", "Cover size", [("Small", "Small"), ("Medium", "Medium"), ("Large", "Large")]),
            .choice("Look.PlayingDetails", "Title and artist", [("Auto", "Automatic"), ("Beside", "Beside the cover"), ("Below", "Below the cover")]),
            .toggle("Look.PlayingArtist", "Show artist"),
            .toggle("Look.PlayingAlbum", "Show album"),
            .choice("Look.Glow", "Glow around the cover", [("Off", "Off"), ("Steady", "Steady"), ("Beat", "Moves with the beat")]),
            .toggle("Look.ShrinkWhenPaused", "Shrink the cover while paused"),
        ]), SettingsGroup("Controls", [
            .toggle("Player.Controls.ShowWhenPaused", "Keep controls visible while paused"),
            .number("Player.Controls.DismissSeconds", "Hide controls after", [0, -1, 1, 2, 3, 5, 10, 30]) {
                $0 == 0 ? "Never" : $0 < 0 ? "When the pointer leaves" : seconds($0)
            },
            .choice("Look.SeekBar", "Seek bar", [("Thin", "Thin"), ("Normal", "Normal"), ("Thick", "Thick")]),
            .toggle("Player.TimeOnSeekBar", "Show times beside the seek bar", "Time played on the left, total on the right"),
            .toggle("Player.TimeRemaining", "Show time left"),
            .choice("Look.BarWidth", "Playback bar width", [("Centred", "Centred"), ("Full", "Full width")]),
            .toggle("Player.ShuffleRepeatInQueue", "Keep shuffle and repeat in the queue", "Turn off to put them on the bar"),
            .toggle("Player.SidebarLightDismiss", "Click outside to close queue and lyrics", "Doesn’t apply while they’re pinned"),
        ])]
    }

    private static var popOutGroups: [SettingsGroup] {
        [SettingsGroup("Window", [
            .choice("PopOut.Size", "Size", [("Small", "Small"), ("Medium", "Medium"), ("Large", "Large")]),
            .choice("PopOut.Place", "Position", [("Cover", "Over the album art"), ("Last", "Where I left it"), ("TopLeft", "Top left"), ("TopRight", "Top right"),
                                                 ("BottomLeft", "Bottom left"), ("BottomRight", "Bottom right")]),
            .toggle("PopOut.OnTop", "Always on top"),
        ]), SettingsGroup("Controls", [
            .toggle("PopOut.KeepControls", "Keep controls visible"),
            .choice("PopOut.Shade", "Darken behind controls", [("Light", "Light"), ("Normal", "Normal"), ("Dark", "Dark")]),
            .toggle("PopOut.TrackText", "Title and artist"),
            .toggle("PopOut.SeekBar", "Seek bar"),
            .toggle("PopOut.SkipButtons", "Previous, next and skip buttons"),
            .toggle("PopOut.Shuffle", "Shuffle button"), .toggle("PopOut.Repeat", "Repeat button"),
            .toggle("PopOut.Lyrics", "Lyrics button"), .toggle("PopOut.Queue", "Queue button"),
        ])]
    }

    // MARK: Playing

    private static var controlsGroups: [SettingsGroup] {
        [SettingsGroup("Controls", [
            .button("Keyboard shortcuts", "See and change them", "Edit Shortcuts…") { _ in ShortcutsEditor.show() },
            .page(.behaviour, "Skip lengths, scroll wheel and pausing"),
        ]), SettingsGroup("Queue", [
            .toggle("Player.Stream.SmartQueue", "Smart queue", "Adds similar songs when the queue runs out"),
            LibrarySettings.heldBack,
            .toggle("Player.QueueFolder", "Play the rest of the folder", "When you open a single file"),
        ])]
    }

    private static var behaviourGroups: [SettingsGroup] {
        let skips = [5, 10, 15, 20, 30]
        return [SettingsGroup("Skipping", [
            .number("Player.Seek.BackSeconds", "Skip back by", skips, seconds),
            .number("Player.Seek.ForwardSeconds", "Skip forward by", skips, seconds),
            .number("Player.Seek.HoldSeconds", "Skip while holding a button", [1, 3, 5, 10], seconds),
            .toggle("Player.PreviousRestarts", "Previous restarts the song", "Press twice for the song before"),
        ]), SettingsGroup("Mouse and volume", [
            .choice("Player.Wheel", "Scroll wheel", [("Nothing", "Do nothing"), ("Volume", "Change volume"), ("Skip", "Skip back or forward")]),
            .number("Player.VolumeStep", "Volume step", "When you use the keyboard or scroll wheel", [1, 2, 5, 10]) { "\($0)%" },
        ]), SettingsGroup("Speed and pausing", [
            .toggle("Player.Speed.Keep", "Remember playback speed"),
            .choice("Player.PauseMinimised", "Pause while minimised", [("Never", "Never"), ("Video", "Videos only"), ("Always", "Always")]),
        ])]
    }

    private static var soundGroups: [SettingsGroup] {
        [SettingsGroup("Sound", [
            device,
            .toggle("Player.SmartVolume", "Even out volume", "Plays every song at about the same loudness. Apple Music and Spotify songs are only turned down, never up"),
            .number("Player.Volume.BoostPercent", "Volume boost", "Lets the volume go above 100%", [0, 25, 50, 75, 100]) { $0 == 0 ? "Off" : "Up to \(100 + $0)%" },
            .toggle("Player.Crossfade.Enabled", "Crossfade", "Fade out at the end of a track while the next one fades in"),
            .slider("Player.Crossfade.Seconds", "Length", 1...12, seconds).when("Player.Crossfade.Enabled"),
        ]), SettingsGroup("Sound effects", [
            preset,
            .command("equaliser", "Equaliser", "Set each band yourself", "Open Equaliser"),
        ])]
    }

    /// Kept with the equaliser, and not among the settings.
    private static var preset: SettingsRow {
        let choices = [("Off", "Off")] + Sound.profiles + [(Sound.own, "Custom")]
        return SettingsRow(title: "Equaliser preset", words: "bass treble " + choices.map(\.1).joined(separator: " ")) {
            let popUp = NSPopUpButton()
            popUp.fill(choices)
            popUp.act { [unowned popUp] in
                let chosen = popUp.selectedItem?.representedObject as? String ?? "Off"
                if chosen == "Off" { Sound.shared.setOn(false) } else { Sound.shared.choose(chosen) }
            }
            let show = { [unowned popUp] in popUp.selectItem(at: max(popUp.indexOfItem(withRepresentedObject: Sound.shared.profile), 0)) }
            // It also changes in its own window and in the menus.
            let followed = Sound.shared.$profile.receive(on: RunLoop.main).sink { _ in show() }
            objc_setAssociatedObject(popUp, &presetKey, followed, .OBJC_ASSOCIATION_RETAIN)
            return (popUp, show)
        }
    }

    /// mpv knows the devices, so it is started to ask, which takes a moment the first time.
    private static var device: SettingsRow {
        let key = "Player.AudioDevice"
        return SettingsRow(title: "Output device", keys: [key], words: "speaker headphones airplay") {
            let made = NSPopUpButton()
            made.size(230, nil)
            (made.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
            made.act { [unowned made] in Settings.shared.set(key, made.selectedItem?.representedObject as? String ?? "") }
            var found: [(String, String)] = []
            let show = {
                let now = Settings.shared.string(key)
                let missing = now.isEmpty || found.contains { $0.0 == now } ? [] : [(now, "Not connected")]
                made.fill([("", "System default")] + found + missing)
                made.selectItem(at: made.indexOfItem(withRepresentedObject: now))
            }
            DispatchQueue.main.async {
                found = (Player.shared.ready()?.devices ?? []).filter { $0.name.hasPrefix("coreaudio/") }.map { ($0.name, $0.description) }
                show()
            }
            return (made, show)
        }
    }

    private static var videoGroups: [SettingsGroup] {
        [SettingsGroup("Video", [
            .choice("Player.Video.AutoResize", "Resize the window to fit the video", [("never", "Never"), ("always", "For every video"), ("launch", "For the first video")]),
            .toggle("Player.Video.Fill", "Crop videos to fill the window"),
            .toggle("Player.Video.Hardware", "Hardware acceleration", "Turn off if videos flicker or look wrong"),
            .choice("Player.DiscStart", "Start discs from", [("Menu", "The menu"), ("Film", "The film")]),
        ]), SettingsGroup("Languages and subtitles", [
            .page(.subtitles, "Font, colour, background and position"),
            LanguageList.row("Player.Tracks.PreferredSubtitles", "Subtitle language"),
            LanguageList.row("Player.Tracks.PreferredAudio", "Audio language"),
            .toggle("Player.Subtitles.EmbedExternal", "Save subtitles into the video file", "Adds any subtitle file you load to the video itself"),
        ]), SettingsGroup("Video controls", [
            .choice("Player.VideoClick", "Click a video", [("PlayPause", "Play or pause"), ("Nothing", "Do nothing")]),
            .choice("Player.VideoDoubleClick", "Double-click a video", [("Skip", "Skip back or forward"), ("FullScreen", "Full screen"), ("Nothing", "Do nothing")]),
            .toggle("Look.ActionSymbols", "Flash play and skip icons over videos"),
        ])]
    }

    private static var subtitleGroups: [SettingsGroup] {
        [SettingsGroup("Text", [
            .wide("", words: "subtitle preview") {
                let made = SubtitlePreview()
                let behind = NSSegmentedControl(labels: ["Picture", "Accent Colour"], trackingMode: .selectOne, target: nil, action: nil)
                behind.selectedSegment = 0
                behind.setAccessibilityLabel("Behind the preview")
                behind.act { [unowned behind, unowned made] in made.isPlain = behind.selectedSegment == 1 }
                let column = stack(.vertical, 8, [made, behind])
                column.alignment = .centerX
                made.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
                return (column, made.restyle)
            },
            .font("Subtitle.FontFamily", "Font", usual: "Default font"),
            .slider("Subtitle.FontSize", "Size", 20...120) { "\($0)" },
            .namedColour("Subtitle.TextColour", "Text colour"),
            .toggle("Subtitle.Outline", "Outline"),
            .namedColour("Subtitle.OutlineColour", "Outline colour").when("Subtitle.Outline"),
            .slider("Subtitle.OutlineSize", "Outline thickness", 0...10) { "\($0)" }.when("Subtitle.Outline"),
            .slider("Subtitle.ShadowDepth", "Shadow", 0...10) { $0 == 0 ? "Off" : "\($0)" },
            .slider("Subtitle.BlurRadius", "Shadow blur", 0...30) { "\($0)" }.when { SettingsStore.int("Subtitle.ShadowDepth") > 0 },
        ]), SettingsGroup("Background and position", [
            .toggle("Subtitle.Background", "Background box"),
            .namedColour("Subtitle.BackgroundColour", "Background colour").when("Subtitle.Background"),
            .slider("Subtitle.BackgroundOpacity", "Background opacity", 0...100, step: 5) { "\($0)%" }.when("Subtitle.Background"),
            .slider("Subtitle.Padding", "Padding", 0...40) { "\($0)" }.when("Subtitle.Background"),
            .slider("Subtitle.CornerRadius", "Corner radius", 0...40) { "\($0)" }.when("Subtitle.Background"),
            .slider("Subtitle.BottomMargin", "Distance from the bottom", 0...60) { "\($0)" },
        ])]
    }

    private static var lyricsGroups: [SettingsGroup] {
        let online = "lyrics:internetFallback"
        return [SettingsGroup("Sources", note: "The title, artist, album and length of a song are sent to the services you leave on, when you open its lyrics.", [
            .toggle(online, "Find lyrics online", "For songs that don’t have any"),
            .toggle("lyrics:internetUntimed", "Look for synced lyrics", "For songs whose lyrics don’t follow the music").when(online),
            .toggle("lyrics:unison", "Unison", "Lyrics provider").when(online),
            .toggle("lyrics:lrcmux", "lrcmux", "Lyrics provider").when(online),
            .toggle("lyrics:lrclib", "LRCLIB", "Lyrics provider").when(online),
            .toggle("lyrics:embed", "Save lyrics into song files", "MP3, FLAC, OGG, Opus, M4A and MP4. Existing lyrics are left alone").when(online),
        ]), SettingsGroup("Text", [
            .font("lyrics:fontFamily", "Font", usual: "Default font"),
            lyricsWeight,
            .slider("lyrics:fontSize", "Size", 12...48, step: 2) { "\($0)" },
            .slider("lyrics:lineSpacing", "Line spacing", 0...24, step: 2) { "\($0)" },
            .choice("lyrics:textAlignment", "Alignment", [("Left", "Left"), ("Center", "Centre"), ("Right", "Right")]),
            .toggle("lyrics:fadeInactiveLines", "Fade other lines"),
            .toggle("lyrics:showCredits", "Show song credits"),
        ]), SettingsGroup("Timing", [
            .toggle("lyrics:wordSync", "Highlight word by word"),
            .slider("lyrics:syncOffsetMs", "Timing offset", "In milliseconds. Below 0 shows them earlier", -2000...2000, step: 50) { $0 > 0 ? "+\($0)" : "\($0)" },
        ])]
    }

    /// The weights that the chosen family has.
    private static var lyricsWeight: SettingsRow {
        let key = "lyrics:fontWeight"
        return SettingsRow(title: "Weight", keys: [key], words: "bold light") {
            let made = NSPopUpButton()
            made.act { [unowned made] in if let chosen = made.selectedItem?.representedObject as? String { SettingsStore.set(key, chosen) } }
            var family: String?
            return (made, {
                let now = SettingsStore.string("lyrics:fontFamily")
                if family != now {
                    family = now
                    var weights = Fonts.weights(now).map(\.0)
                    if weights.isEmpty { weights = ["Light", "Normal", "Medium", "SemiBold", "Bold"] }
                    made.fill(weights.map { ($0, spaced($0)) })
                }
                let chosen = SettingsStore.string(key)
                if made.indexOfItem(withRepresentedObject: chosen) < 0 { made.fill(made.itemArray.map { ($0.representedObject as! String, $0.title) } + [(chosen, spaced(chosen))]) }
                made.selectItem(at: made.indexOfItem(withRepresentedObject: chosen))
            })
        }
    }

    /// `SemiBold` as words.
    private static func spaced(_ name: String) -> String {
        name.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
    }

    // MARK: Online

    private static var onlineGroups: [SettingsGroup] {
        let streams = "Player.Stream.Enabled"
        return [SettingsGroup("Online playback", [
            .toggle(streams, "Play from the internet", "Apple Music, Spotify, YouTube and other links"),
            .choice("Player.Stream.Quality", "Video quality", "For YouTube and other online videos",
                    [("auto", "Best available"), ("1080", "Up to 1080p"), ("720", "Up to 720p"), ("audio", "Audio only")]).when(streams),
            .toggle("Player.Stream.BrowserCookies", "Use my Safari sign-in", "Lets you play age-restricted and members-only videos. macOS only allows this for apps with Full Disk Access").when(streams),
            .button("Online videos need yt-dlp", "Install yt-dlp and add it to your PATH", "Get yt-dlp") { _ in Links.open("https://github.com/yt-dlp/yt-dlp/wiki/Installation") }
                .when(streams).shown { !YtDlp.isInstalled },
        ])]
    }

    private static var onlineInfoGroups: [SettingsGroup] {
        let pictures = "Internet.ArtistArt"
        return [SettingsGroup("", note: "Artist and album names are sent to online services.", [
            .toggle(pictures, "Artist pictures", "Found by name, for artists who don’t have one"),
            .toggle("Library.AnimatedArt", "Animated covers", "From Apple Music, for albums and artists that have them"),
            .toggle("Internet.ArtistInfo", "Artist biographies").when(pictures),
            .toggle("Internet.AlbumInfo", "Album descriptions").when(pictures),
            .toggle("Internet.SimilarArtists", "Suggest artists I don’t have", "When off, similar artists only come from your library").when(pictures),
        ])]
    }

    private static var serviceGroups: [SettingsGroup] {
        [SettingsGroup("Music services", [
            .wide("Accounts", words: "apple music spotify sign in out") { (AccountsView(inset: 0), {}) }.shown { Commands.all["streaming.accounts"] != nil },
            .choice("Streaming.FirstService", "Stream with", "Plays songs from this service when it has them, and searches it first",
                    [("Automatic", "Each song’s own service"), ("AppleMusic", "Apple Music"), ("Spotify", "Spotify")]),
            .choice("Streaming.Explore", "Explore page", "What it shows when you open Rise", [("AppleMusic", "Apple Music"), ("Spotify", "Spotify"), ("Together", "Everything together")]),
        ])]
    }

    static func seconds(_ number: Int) -> String { number == 1 ? "1 second" : "\(number) seconds" }
}

private var presetKey = 0

extension SettingsRow {
    /// A switch whose two sides have names of their own.
    static func choice(_ key: String, _ title: String, at sides: [(String, Bool)]) -> SettingsRow {
        SettingsRow(title: title, keys: [key], words: sides.map(\.0).joined(separator: " ")) {
            let made = NSPopUpButton()
            made.addItems(withTitles: sides.map(\.0))
            made.act { [unowned made] in SettingsStore.set(key, sides[max(made.indexOfSelectedItem, 0)].1) }
            return (made, { made.selectItem(at: sides.firstIndex { $0.1 == SettingsStore.bool(key) } ?? 0) })
        }
    }
}

@MainActor
enum Links {
    static func open(_ address: String) { if let url = URL(string: address) { NSWorkspace.shared.open(url) } }
}

/// Languages by name, the most wanted first.
@MainActor
enum LanguageList {
    static let codes = (try? Core.call("tracks.languages")).flatMap(Core.object) as? [String] ?? []

    static func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    static func row(_ key: String, _ title: String) -> SettingsRow {
        .wide(title, "Most preferred first. Drag to change the order", keys: [key], words: codes.map(name).joined(separator: " ")) {
            let set = { (codes: [String]) in
                // An empty list is no choice, which is the languages of the Mac.
                if codes.isEmpty { Settings.shared.remove(key) } else { Settings.shared.set(key, codes.joined(separator: ",")) }
            }
            let made = EditableList(title, empty: "Any language", height: 82, add: { button in
                let now = Settings.shared.languages(key)
                let rest = codes.filter { !now.contains($0) }.map { ($0, name($0)) }.sorted { $0.1.localizedCompare($1.1) == .orderedAscending }
                NSMenu(rest.map { code, name in ActionItem(name) { set(now + [code]) } }).drop(from: button)
            }, removed: { gone in set(Settings.shared.languages(key).filter { !gone.contains($0) }) }, ordered: set)
            return (made, { made.items = Settings.shared.languages(key).map { .init(id: $0, title: name($0), details: $0) } })
        }
    }
}

/// The subtitles as they will be, over what may be behind them.
final class SubtitlePreview: NSView {
    private let words = SubtitleView()
    private let back = GradientView()
    /// Over the accent colour, and not over something like a film. Only here, so it isn't kept.
    var isPlain = false { didSet { paint() } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        size(nil, 150)
        paint()
        add(back, words)
        back.fill(self)
        words.bottom = words.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20)
        activate(words.bottom, words.centerXAnchor.constraint(equalTo: centerXAnchor), words.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.94))
        words.fit(560)
        words.show(["The quick brown fox", "jumps over the lazy dog"])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Subtitle preview")
    }

    required init?(coder: NSCoder) { fatalError() }

    private func paint() {
        back.colours = isPlain ? [Theme.accent, Theme.accent] : [NSColor(rgb: 0x7FB2D9), NSColor(rgb: 0xD9B48A), NSColor(rgb: 0x3E5A3A)]
    }

    func restyle() {
        words.restyle()
        if isPlain { paint() }
    }
}
