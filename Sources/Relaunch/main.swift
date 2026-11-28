import AppKit

// Process entry points run on the main thread; make the same actor boundary
// explicit for the MainActor application delegate and model.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
