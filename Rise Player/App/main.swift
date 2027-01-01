import AppKit

// Before all else: this may start the app over with a newer core.
CoreFiles.load()

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
