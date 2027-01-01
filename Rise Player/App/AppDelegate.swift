import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) var window: NSWindow!
    private var root: RootViewController!
    private var behaviour: WindowBehaviour!

    func applicationWillFinishLaunching(_ notification: Notification) {
        Theme.apply()
        Parts.start()
        Spare.start()
        NSApp.mainMenu = MainMenu.make()
        makeWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Library.shared.start()
        Engine.warmUp()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        Welcome.showIfNew()
        // Up for a while, so the core it runs on is one it starts with.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { CoreFiles.started(); SignInSheet.tidy(); PictureStore.tidy() }
    }

    private func makeWindow() {
        let size = WindowBehaviour.usualSize
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 720, height: 520)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = .fullScreenPrimary
        // It gets the place it had last time while it is empty, and then is laid out only once.
        window.center()
        window.setFrameAutosaveName("Main")
        let place = window.frame
        root = RootViewController()
        window.contentViewController = root
        window.toolbar = root.makeToolbar()
        window.toolbarStyle = .unified
        window.setFrame(place, display: false)
        behaviour = WindowBehaviour(window)
        behaviour.open()
    }

    // MARK: Opening

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { Player.shared.open(files) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if PopOut.shared.isShown { PopOut.shared.giveBack() } else { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let player = Player.shared
        guard let now = player.now else { return nil }
        let title = NSMenuItem(title: now.title, action: nil, keyEquivalent: "")
        title.isEnabled = false
        return NSMenu([title, ActionItem(player.isPlaying ? "Pause" : "Play") { player.togglePause() },
                       ActionItem("Next") { player.next() }, ActionItem("Previous") { player.previous() }])
    }

    func windowDidExitFullScreen(_ notification: Notification) { root.fullScreenChanged() }
    func windowDidEnterFullScreen(_ notification: Notification) { root.fullScreenChanged() }

    /// The music carries on without the window; a video does not.
    func windowWillClose(_ notification: Notification) {
        let player = Player.shared
        if player.now?.isVideo == true, player.isPlaying, !PopOut.shared.isShown { player.togglePause() }
    }

    /// What is being converted or copied would be lost.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Activity.shared.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit while files are being converted or copied?"
        alert.informativeText = "What isn’t finished will be cancelled."
        alert.addDestructiveButton("Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        // They take away what is half done, which takes a moment, but not for ever.
        Activity.shared.stopAll()
        let latest = Date().addingTimeInterval(10)
        let look = Timer(timeInterval: 0.1, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard !Activity.shared.isBusy || Date() > latest else { return }
                timer.invalidate()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        for mode in [RunLoop.Mode.common, .modalPanel] { RunLoop.main.add(look, forMode: mode) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { Player.shared.shutDown() }
}
