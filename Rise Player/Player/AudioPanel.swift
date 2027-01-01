import AppKit
import Combine

/// Everything about the sound that is wanted while listening, at the button for the volume.
final class AudioPanel: NSViewController {
    private static weak var shown: NSPopover?
    private var follow: Set<AnyCancellable> = []

    static func show(from view: NSView) {
        if let shown { return shown.close() }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = AudioPanel()
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        shown = popover
    }

    override func loadView() {
        let player = Player.shared, settings = Settings.shared
        view = NSView()
        let mute = IconButton("speaker.wave.2.fill", "Mute", side: 28, points: 13) { player.toggleMute() }
        let volume = VolumeSlider()
        let percent = label("", 11, .regular, .secondaryLabelColor)
        percent.font = Typeface.digits(11, .regular)
        percent.alignment = .right
        percent.size(38, nil)
        let line = stack(.horizontal, 6, [mute, volume, percent])
        player.$volume.combineLatest(player.$isMuted).receive(on: RunLoop.main).sink { level, muted in
            mute.set(VolumeSlider.symbol(level, muted), muted ? "Unmute" : "Mute")
            percent.stringValue = "\(muted ? 0 : level)%"
        }.store(in: &follow)

        let equaliser = ChoiceButton("Equaliser") { Self.taken(PlaybackMenus.equaliser()) }
        let output = ChoiceButton("Output device") { Self.taken(PlaybackMenus.devices()) }
        let crossfade = ChoiceButton("Crossfade") { Self.taken(PlaybackMenus.crossfade()) }
        let boost = ChoiceButton("Volume boost") { Self.taken(PlaybackMenus.boost()) }
        let smart = ClosureSwitch("Even out volume", settings.bool("Player.SmartVolume")) { settings.set("Player.SmartVolume", $0) }
        Sound.shared.objectWillChange.receive(on: RunLoop.main).sink { equaliser.refresh() }.store(in: &follow)
        let cast = ActionButton(title: player.castsTo ?? "This Mac", image: symbol("tv.badge.wifi", 12)) {}
        cast.bezelStyle = .push
        cast.imagePosition = .imageLeading
        cast.imageHugsTitle = true
        cast.target = self
        cast.action = #selector(showDevices)
        cast.isEnabled = player.castsTo != nil || Casting.can(player.now?.path)
        cast.setAccessibilityLabel("Play on")
        player.$castsTo.receive(on: RunLoop.main).sink { cast.title = $0 ?? "This Mac" }.store(in: &follow)

        // Spotify's own devices, for its songs.
        let isSpotify = player.online.service == .spotify
        let spotify = ChoiceButton("Spotify device") { StreamingPart.devices() }
        NotificationCenter.default.publisher(for: .spotifyDevicesChanged).receive(on: RunLoop.main).sink { _ in spotify.refresh() }.store(in: &follow)

        let rows = form([("Output", output), ("Play on", cast)] + (isSpotify ? [("Spotify on", spotify)] : []) + [ ("Equaliser", equaliser), ("Crossfade", crossfade), ("Volume boost", boost), ("Even out volume", smart)])
        rows.cell(for: smart)?.xPlacement = .leading
        output.widthAnchor.constraint(equalToConstant: 170).isActive = true
        view.add(line, rows)
        view.size(320, nil)
        activate(line.topAnchor.constraint(equalTo: view.topAnchor, constant: 14), line.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14), line.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                 rows.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 12), rows.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                 rows.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16), rows.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16))
    }

    @objc private func showDevices(_ sender: NSButton) { CastMenu().menu.drop(from: sender) }

    private static func taken(_ item: NSMenuItem) -> [NSMenuItem] {
        let items = item.submenu?.items ?? []
        item.submenu?.removeAllItems()
        return items
    }
}
