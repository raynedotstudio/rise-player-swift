import AppKit
import Combine

@MainActor
enum PlayerPart {
    private static var player: Player { Player.shared }
    private static var root: RootViewController? { RootViewController.current }
    private static var hasMedia: Bool { player.now != nil }
    private static var isVideo: Bool { player.now?.isVideo ?? false }

    static func start() {
        transport()
        sound()
        video()
        looks()
        PopOut.shared.start()
        // Known from the start, so that the first song is not without its equaliser.
        _ = Sound.shared
        watch()
    }

    private static var follow: Set<AnyCancellable> = []

    private static func watch() {
        let centre = NotificationCenter.default
        centre.publisher(for: .settingChanged).receive(on: RunLoop.main).sink { note in
            // Whoever turns one of these on wants it to follow the music, wherever they did so.
            let settings = Settings.shared
            if note.object as? String == "Look.Glow", settings.string("Look.Glow") == "Beat" { Hearing.want() }
            if note.object as? String == "Player.VisualiserMode", settings.bool("Player.VisualiserMode") { Hearing.want() }
        }.store(in: &follow)
    }

    private static func add(_ id: String, _ title: String, _ symbol: String, _ available: @escaping () -> Bool, _ on: @escaping () -> Bool, _ run: @escaping () -> Void) {
        Commands.add(id, title, symbol, available: available, on: on, run)
    }

    private static func transport() {
        add("playPause", "Play or Pause", "playpause", { hasMedia }, { player.isPlaying }) { player.togglePause() }
        add("stop", "Stop", "stop", { hasMedia }, { false }) { player.stop() }
        add("previous", "Previous", "backward.end", { hasMedia }, { false }) { player.previous() }
        add("next", "Next", "forward.end", { player.hasNext }, { false }) { player.next() }
        add("skipBack", "Skip Back", "gobackward", { hasMedia }, { false }) { player.skip(forward: false) }
        add("skipForward", "Skip Forward", "goforward", { hasMedia }, { false }) { player.skip(forward: true) }
        add("previousChapter", "Previous Chapter", "chevron.backward.to.line", { !player.chapters.isEmpty }, { false }) { player.stepChapter(forward: false) }
        add("nextChapter", "Next Chapter", "chevron.forward.to.line", { !player.chapters.isEmpty }, { false }) { player.stepChapter(forward: true) }
        add("shuffle", "Shuffle", "shuffle", { player.queue.files.count > 1 }, { player.queue.isShuffling }) { player.toggleShuffle() }
        add("repeat", "Repeat", "repeat", { true }, { player.queue.repeats != .off }) { player.cycleRepeat() }
        add("stopAfter", "Stop After This Song", "stop.circle", { hasMedia }, { player.queue.stopsAfter }) { player.toggleStopAfter() }
        add("slower", "Slower", "tortoise", { hasMedia }, { false }) { player.stepSpeed(faster: false) }
        add("faster", "Faster", "hare", { hasMedia }, { false }) { player.stepSpeed(faster: true) }
        add("queue", "Queue", "list.bullet", { hasMedia }, { isShown(.queue) }) { show(.queue) }
        add("lyrics", "Lyrics", "quote.bubble", { hasMedia && !isVideo }, { isShown(.lyrics) }) { show(.lyrics) }
        add("nowPlaying", "Now Playing", "play.rectangle", { hasMedia }, { root?.isShowingPlayer ?? false }) { root?.togglePlayer() }
        add("compactOverlay", "Pop-Out Player", "pip.enter", { hasMedia }, { PopOut.shared.isShown }) { PopOut.shared.toggle() }
        add("fullScreen", "Full Screen", "arrow.up.left.and.arrow.down.right", { hasMedia }, { root?.view.window?.styleMask.contains(.fullScreen) ?? false }) {
            root?.showPlayer()
            root?.view.window?.toggleFullScreen(nil)
        }
        add("share", "Share…", "square.and.arrow.up", { hasMedia }, { false }) { Actions.share(from: nil) }
        add("openFileLocation", "Show in Finder", "folder", { player.now.map { !$0.path.contains("://") } ?? false }, { false }) { Actions.showInFinder() }
        add("mediaInformation", "Media Information", "info.circle", { hasMedia }, { false }) { MediaInformation.show() }
        add("console", "Advanced Console", "terminal", { player.engine != nil }, { false }) { ConsoleWindow.show() }
        // Its name among the playback buttons.
        add("open", "Open…", "folder", { true }, { false }) { Actions.open() }
    }

    private static func isShown(_ panel: NowPlayingViewController.Panel) -> Bool { PopOut.shared.isShown ? PopOut.shared.drawer == panel : root?.panel == panel }

    private static func show(_ panel: NowPlayingViewController.Panel) {
        if PopOut.shared.isShown { PopOut.shared.toggle(panel) } else { root?.togglePanel(panel) }
    }

    private static func sound() {
        add("volumeUp", "Volume Up", "speaker.plus", { true }, { false }) { player.nudgeVolume(up: true) }
        add("volumeDown", "Volume Down", "speaker.minus", { true }, { false }) { player.nudgeVolume(up: false) }
        add("mute", "Mute", "speaker.slash", { true }, { player.isMuted }) { player.toggleMute() }
        // For the settings' own reset: the equaliser is kept in a file of its own.
        add("sound.reset", "Reset Equaliser", "slider.vertical.3", { true }, { false }) { Sound.shared.setOn(false) }
        add("equaliser", "Equaliser", "slider.vertical.3", { true }, { EqualiserWindow.isShown }) { EqualiserWindow.toggle() }
        add("cast", "Play On…", "tv.badge.wifi", { player.castsTo != nil || Casting.can(player.now?.path) }, { player.castsTo != nil }) { CastMenu().popUp() }
    }

    private static func video() {
        add("snapshot", "Take Snapshot…", "camera", { isVideo }, { false }) { Actions.savePicture() }
        add("copySnapshot", "Copy Snapshot", "camera.on.rectangle", { isVideo }, { false }) { Picture.shared.copyPicture() }
        add("zoom", "Zoom to Fill", "arrow.up.left.and.down.right.magnifyingglass", { isVideo }, { Picture.shared.fills }) { Picture.shared.setFit(fills: !Picture.shared.fills) }
        add("rotate", "Rotate Clockwise", "rotate.right", { isVideo }, { false }) { Picture.shared.rotate() }
        add("nextFrame", "Next Frame", "forward.frame", { isVideo }, { false }) { Picture.shared.stepFrame(forward: true) }
        add("previousFrame", "Previous Frame", "backward.frame", { isVideo }, { false }) { Picture.shared.stepFrame(forward: false) }
        add("skipIntro", "Skip Intro", "forward.end.alt", { player.offersSkip }, { false }) { player.skipIntro() }
        add("videoAdjustments", "Video Adjustments", "slider.horizontal.below.rectangle", { isVideo }, { VideoAdjustments.isShown || isShown(.video) }) {
            // The small player has no side.
            if PopOut.shared.isShown || VideoAdjustments.isShown { VideoAdjustments.toggle() } else { show(.video) }
        }
        let look = LookAround.shared, step = 10.0
        let turns: [(String, String, String, () -> Void)] = [
            ("lookLeft", "Look Left", "arrow.left", { look.turn(right: -step, up: 0) }), ("lookRight", "Look Right", "arrow.right", { look.turn(right: step, up: 0) }),
            ("lookUp", "Look Up", "arrow.up", { look.turn(right: 0, up: step) }), ("lookDown", "Look Down", "arrow.down", { look.turn(right: 0, up: -step) }),
            ("lookCloser", "Zoom In", "plus.magnifyingglass", { look.widen(-step) }), ("lookWider", "Zoom Out", "minus.magnifyingglass", { look.widen(step) }),
            ("resetView", "Reset View", "scope", { look.reset() }),
        ]
        for (id, title, name, run) in turns { add(id, title, name, { look.isOn }, { false }, run) }
    }

    private static func looks() {
        Commands.add("visualiser", "Show Visualiser", "waveform.path.ecg.rectangle", available: { hasMedia && !isVideo }, on: { Settings.shared.bool("Player.VisualiserMode") }) {
            let on = !Settings.shared.bool("Player.VisualiserMode")
            if on { Hearing.want() }
            Settings.shared.set("Player.VisualiserMode", on)
            if on { root?.showPlayer() }
        }
        Commands.add("visualisers", "Choose Visualiser…", "square.grid.2x2") { VisualiserPicker.show() }
    }
}
