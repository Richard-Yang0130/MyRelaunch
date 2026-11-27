import AppKit
import ServiceManagement

/// Moves the app to the Trash after confirmation while preserving user layout
/// and settings. Data deletion is a separate, explicit flow for the release phase.
enum Uninstaller {
    static func confirmAndRun() {
        let alert = NSAlert()
        alert.messageText = "Uninstall My Relaunch?"
        var details = "This moves My Relaunch to the Trash and preserves its layout and settings"
        if SystemPinch.relaunchTurnedItOff { details += ", and restores macOS's pinch setting" }
        alert.informativeText = details + "."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        NSApp.unhide(nil)
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run()
    }

    static func run() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.myrelaunch.launchpad"

        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        where app != NSRunningApplication.current {
            app.terminate()
        }

        if SystemPinch.relaunchTurnedItOff { SystemPinch.set(true, wait: true) }
        do { try SMAppService.mainApp.unregister() } catch {
            debugLog("uninstall: login item: \(error.localizedDescription)")
        }

        let app = Bundle.main.bundleURL
        do {
            try FileManager.default.trashItem(at: app, resultingItemURL: nil)
            debugLog("uninstall: moved \(app.path) to the Trash; layout preserved")
        } catch {
            let alert = NSAlert()
            alert.messageText = "My Relaunch could not be moved to the Trash"
            alert.informativeText = "Layout and settings remain preserved. Drag MyRelaunch.app to the Trash manually."
            NSApp.activate()
            alert.runModal()
        }
        NSApp.terminate(nil)
    }
}
