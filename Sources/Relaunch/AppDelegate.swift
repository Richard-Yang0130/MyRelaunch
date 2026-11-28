import AppKit
import os
import QuartzCore
import ServiceManagement
import SwiftUI

/// Full-screen, borderless, above the Dock and menu bar, on every Space.
/// A non-activating panel, so it can take the keyboard even when macOS
/// refuses to activate the app (cooperative activation, macOS 14+) while
/// another app such as VS Code or Chrome is frontmost.
final class RelaunchWindow: NSPanel {
    init(model: RelaunchModel) {
        super.init(contentRect: NSScreen.main?.frame ?? .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: RootView(model: model))
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private struct WallpaperContext: Equatable {
        let displayID: NSNumber?
        let size: CGSize
        let scale: CGFloat
        let appearance: NSAppearance.Name
    }

    let model = RelaunchModel()
    private var statusItem: NSStatusItem?
    private var wallpaperContext: WallpaperContext?
    private var window: RelaunchWindow!
    private var hotKey: HotKey?
    private var monitors: [Any] = []
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var rescanWork: DispatchWorkItem?
    private var appearanceObservation: NSKeyValueObservation?
    private var benchmark: PerformanceBenchmark?
    private var activeOpening: PerformanceProbe.Opening?
    private var hasOpened = false
    private var cornerArmed = true
    private var isTerminating = false

    private var isShown: Bool { window.isVisible && !model.isHiding }
    private var keepsVisibleForCapture: Bool { ProcessInfo.processInfo.environment["MYRELAUNCH_CAPTURE"] == "1" }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--uninstall") { return Uninstaller.runLocalized() }
        let launchedAtLogin = Self.launchedAsLoginItem || CommandLine.arguments.contains("--background")
            || Updater.consumeRelaunchFlag()
        NSApp.mainMenu = Self.makeMenu()
        // No permanent ProcessInfo assertion: App Nap remains available while
        // the launcher is hidden. Visible icon/wallpaper work is scoped to a session.
        model.bootstrap()
        model.accessibilityReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window = RelaunchWindow(model: model)
        model.onHide = { [weak self] in
            guard let self else { return }
            debugLog("orderOut")
            self.window.orderOut(nil)
            if let opening = self.activeOpening {
                PerformanceProbe.shared.markClosed(opening)
                self.activeOpening = nil
            }
            // Only after an alert activated the app: hand focus back.
            if NSApp.isActive { NSApp.hide(nil) }
            Updater.shared.installIfPending()
        }

        LoginItem.sync()
        installStatusItem()
        installMonitors()
        installHotKey()
        installHotCorner()
        if PinchGesture.enabled { installPinch() }
        watchApplicationFolders()
        watchWallpaper()
        Updater.shared.isShown = { [weak self] in self?.isShown ?? false }
        Updater.shared.start()

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isShown, !self.keepsVisibleForCapture else { return }
                debugLog("resigned active -> hide")
                self.model.hide()
            }
        }
        // The panel can be key while the app is inactive, so also hide when
        // another window or app takes the keyboard.
        nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isShown, !self.keepsVisibleForCapture else { return }
                debugLog("resigned key -> hide")
                self.model.hide()
            }
        }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isShown, let screen = self.window.screen { self.place(on: screen) }
                self.refreshCurrentWallpaper()
            }
        }
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshCurrentWallpaper() }
        }
        // A Space transition invalidates the old display context immediately;
        // no prewarm or late result is allowed to publish into the next Space.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.wallpaperContext = nil
                guard self.window.isVisible else { return }
                debugLog("space changed -> hide now")
                self.model.hideNow()
            }
        }

        if !launchedAtLogin {
            if PinchGesture.enabled { offerLocalizedPinchTakeover() }
            show()
        } else if let screen = NSScreen.main {
            prepareWallpaper(on: screen)
        }
        benchmark = PerformanceBenchmark.startIfEnabled(
            environment: ProcessInfo.processInfo.environment,
            model: model,
            show: { [weak self] in self?.show() },
            hide: { [weak self] in self?.model.hide() }
        )
        if keepsVisibleForCapture {
            let query = ProcessInfo.processInfo.environment["MYRELAUNCH_CAPTURE_QUERY"]
            let pageOffset = ProcessInfo.processInfo.environment["MYRELAUNCH_CAPTURE_PAGE_OFFSET"].flatMap(Double.init)
            let capturePage = ProcessInfo.processInfo.environment["MYRELAUNCH_CAPTURE_PAGE"].flatMap(Int.init)
            if query != nil || pageOffset != nil || capturePage != nil {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for _ in 0..<100 {
                        if self.model.isStableForBenchmark {
                            if let query, !query.isEmpty { self.model.setQuery(query) }
                            if let capturePage { self.model.setPage(capturePage, ctx: .main, animated: false) }
                            if let pageOffset {
                                self.model.main.trackPosition(CGFloat(self.model.main.page) - CGFloat(pageOffset))
                            }
                            debugLog("capture query=\(query ?? "nil") results=\(self.model.results.count) offset=\(pageOffset ?? 0) visibility=\(self.model.visibility)")
                            return
                        }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
            }
        }
    }

    /// Clicking the Dock icon (or opening the app again) toggles, exactly like
    /// Launchpad's Dock tile.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        toggle()
        return false
    }

    func toggle() {
        isShown ? model.hide() : show()
    }

    func show() {
        let performanceOpening = PerformanceProbe.shared.beginOpening(kind: hasOpened ? .warm : .cold)
        hasOpened = true
        activeOpening = performanceOpening

        let mouse = NSEvent.mouseLocation
        let screen: NSScreen
        if keepsVisibleForCapture, ProcessInfo.processInfo.environment["MYRELAUNCH_CAPTURE_MAIN_SCREEN"] == "1" {
            screen = NSScreen.screens.first ?? NSScreen.main!
        } else {
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
        }
        let t0 = CFAbsoluteTimeGetCurrent()
        place(on: screen)
        let opening = model.prepareToShow()
        // Static wallpaper comes only from NSWorkspace's public screen mapping.
        // A cold image load never blocks presentation; its latest committed result
        // publishes image + luminance together when ready.
        prepareWallpaper(on: screen)

        // Don't activate the app. Activating switches to a Space that holds one
        // of its windows (AppKit's text-input helpers stay on the Space they
        // were made on), and the round trip through the window server is slow.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        window.makeKeyAndOrderFront(nil)
        PerformanceProbe.shared.markShow(performanceOpening)
        markFirstFrameCommitAfterDisplay(performanceOpening)
        model.animateIn(opening, performanceOpening: performanceOpening)
        debugLog("show on \(screen.frame) in \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) ms, key=\(window.isKeyWindow)")
    }

    /// Surround the real AppKit display with a Core Animation transaction. Its
    /// completion is a frame-commit callback, not a timer standing in for one.
    private func markFirstFrameCommitAfterDisplay(_ opening: PerformanceProbe.Opening) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeOpening == opening,
                      self.window.isVisible,
                      self.model.visibility == .presenting || self.model.visibility == .visible
                else { return }
                PerformanceProbe.shared.markFirstFrameCommit(opening)
            }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.commit()
    }

    private func refreshCurrentWallpaper() {
        wallpaperContext = nil
        if isShown, let screen = window.screen { prepareWallpaper(on: screen) }
    }

    private func prepareWallpaper(on screen: NSScreen) {
        let appearance = NSApp.effectiveAppearance
        let context = WallpaperContext(
            displayID: screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            size: screen.frame.size,
            scale: screen.backingScaleFactor,
            appearance: appearance.name
        )
        if context == wallpaperContext, model.wallpaper != nil { return }
        if context != wallpaperContext { model.invalidateWallpaper() }
        wallpaperContext = context
        model.refreshWallpaper(for: screen, appearance: appearance)
    }

    private func place(on screen: NSScreen) {
        if window.frame != screen.frame { window.setFrame(screen.frame, display: false) }
        model.size = screen.frame.size
        model.topInset = screen.safeAreaInsets.top
    }

    // MARK: Input

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        let name = L10n.text("app.name")
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            for center in [CGPoint(x: 4.5, y: 7), CGPoint(x: 9, y: 9), CGPoint(x: 13.5, y: 11)] {
                let stroke = NSBezierPath(
                    roundedRect: CGRect(x: -1.4, y: -4.6, width: 2.8, height: 9.2),
                    xRadius: 1.1,
                    yRadius: 1.1
                )
                var transform = AffineTransform(rotationByDegrees: -22)
                transform.tX = center.x
                transform.tY = center.y
                stroke.transform(using: transform)
                stroke.fill()
            }
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = name
        item.button?.image = icon
        item.button?.toolTip = name
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent, event.type == .rightMouseUp else {
            toggle()
            return
        }
        let menu = NSMenu()
        let pinch = NSMenuItem(title: L10n.text("menu.enablePinch"), action: #selector(togglePinch), keyEquivalent: "")
        pinch.target = self
        pinch.state = PinchGesture.enabled ? .on : .off
        menu.addItem(pinch)
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.text("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        NSMenu.popUpContextMenu(menu, with: event, for: sender)
    }

    @objc private func togglePinch() {
        if PinchGesture.enabled {
            PinchGesture.stop()
            UserDefaults.standard.set(false, forKey: "pinch")
        } else if installPinch() {
            UserDefaults.standard.set(true, forKey: "pinch")
        }
    }

    private func installMonitors() {
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isShown, e.window == nil || e.window == self.window else { return e }
            return self.model.handleKey(e) ? nil : e
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, self.isShown, e.window == nil || e.window == self.window else { return e }
            return self.model.handleScroll(e) ? nil : e
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let held = e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option
            if self?.model.optionHeld != held { self?.model.optionHeld = held }
            return e
        } as Any)
    }

    /// None by default: Launchpad had none, and ⌥Space belongs to apps such as
    /// Claude and ChatGPT. Opt in with
    /// `defaults write com.myrelaunch.launchpad hotkey "ctrl+opt+l"`.
    private func installHotKey() {
        guard let spec = UserDefaults.standard.string(forKey: "hotkey"), !spec.isEmpty else { return }
        hotKey = HotKey(spec: spec) { [weak self] in self?.toggle() }
        if hotKey == nil { NSLog("MyRelaunch: could not register hotkey '\(spec)'") }
    }

    /// Pinch in opens, spread out closes, like Launchpad's gesture.
    @discardableResult
    private func installPinch() -> Bool {
        PinchGesture.start { [weak self] kind in
            guard let self else { return }
            debugLog("pinch: \(kind)")
            switch kind {
            case .pinchIn: if !self.isShown { self.show() }
            // macOS is about to slide to another Space, and the grid would
            // ride along on top of it and fade out over the new one.
            case .swipe: if self.isShown { self.model.hideNow() }
            case .spreadOut:
                if self.isShown { self.model.hide() }
                // macOS's spread is off along with its pinch; stand in for it.
                else if !SystemPinch.isEnabled { SystemPinch.showDesktop() }
            }
        }
    }

    /// Optional: `defaults write com.myrelaunch.launchpad hotCorner bottomLeft`
    /// (topLeft, topRight, bottomLeft, bottomRight). Mouse-move monitors need
    /// no special permission.
    private func installHotCorner() {
        guard let corner = UserDefaults.standard.string(forKey: "hotCorner"), !corner.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] _ in self?.checkCorner(corner) }
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: handler) as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { handler($0); return $0 } as Any)
    }

    private func checkCorner(_ corner: String) {
        let p = NSEvent.mouseLocation
        guard let f = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) })?.frame else { return }
        let left = p.x <= f.minX + 1, right = p.x >= f.maxX - 2
        let bottom = p.y <= f.minY + 1, top = p.y >= f.maxY - 2
        let hit: Bool
        switch corner {
        case "topLeft": hit = top && left
        case "topRight": hit = top && right
        case "bottomLeft": hit = bottom && left
        case "bottomRight": hit = bottom && right
        default: hit = false
        }
        if hit && cornerArmed { cornerArmed = false; toggle() }
        if !hit { cornerArmed = true }
    }

    // MARK: Wallpaper

    /// Watches changes only while visible. The Store is an event source, not a
    /// wallpaper resolver; the coordinator still obtains the image through the
    /// public NSWorkspace screen mapping and defaults dynamic resolution to nil.
    private func watchWallpaper() {
        let store = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store")
        let fd = open(store.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        var pending: DispatchWorkItem?
        src.setEventHandler { [weak self] in
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.refreshCurrentWallpaper() }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watchers.append(src)
    }

    // MARK: Installs and removals

    private func watchApplicationFolders() {
        for url in AppCatalog.watchedFolders {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            src.setEventHandler { [weak self] in self?.scheduleRescan() }
            src.setCancelHandler { close(fd) }
            src.resume()
            watchers.append(src)
        }
    }

    private func scheduleRescan() {
        rescanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.model.refreshCatalog() }
        rescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    /// Stop accepting edits, submit any canceled debounce, and let the single
    /// repository writer finish its newest revision before AppKit terminates.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating { return .terminateLater }
        isTerminating = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error = await model.finishPersistence() {
                isTerminating = false
                let alert = NSAlert()
                alert.messageText = L10n.text("error.quitSave.title")
                alert.informativeText = L10n.format("error.quitSave.message", error.localizedDescription)
                NSApp.unhide(nil)
                NSApp.activate()
                alert.runModal()
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func offerLocalizedPinchTakeover() {
        let asked = "askedSystemPinch"
        guard SystemPinch.isEnabled, !UserDefaults.standard.bool(forKey: asked) else { return }
        UserDefaults.standard.set(true, forKey: asked)
        let alert = NSAlert()
        alert.messageText = L10n.text("pinch.offer.title")
        alert.informativeText = L10n.text("pinch.offer.message")
        alert.addButton(withTitle: L10n.text("pinch.offer.enable"))
        alert.addButton(withTitle: L10n.text("action.notNow"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            SystemPinch.set(false)
        } else {
            UserDefaults.standard.set(false, forKey: "turnedOffSystemPinch")
        }
    }

    // MARK: Misc

    private static var launchedAsLoginItem: Bool {
        guard let ev = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return ev.eventID == kAEOpenApplication
            && ev.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Invisible (the window covers the menu bar) but needed so text editing
    /// shortcuts work in the search field.
    private static func makeMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.text("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: L10n.text("menu.edit"))
        edit.addItem(withTitle: L10n.text("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L10n.text("menu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L10n.text("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L10n.text("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L10n.text("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L10n.text("menu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }
}

extension Uninstaller {
    /// Localized front end for the existing uninstall flow. Keeping the flow
    /// here leaves the system integration module and its behavior untouched.
    static func confirmAndRunLocalized() {
        let alert = NSAlert()
        alert.messageText = L10n.text("uninstall.confirm.title")
        var details = L10n.text("uninstall.confirm.base")
        if SystemPinch.relaunchTurnedItOff { details += L10n.text("uninstall.confirm.pinch") }
        alert.informativeText = details + L10n.text("punctuation.fullStop")
        alert.addButton(withTitle: L10n.text("action.uninstall"))
        alert.addButton(withTitle: L10n.text("action.cancel"))
        alert.buttons[0].hasDestructiveAction = true
        NSApp.unhide(nil)
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runLocalized()
    }

    static func runLocalized() {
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
            alert.messageText = L10n.text("uninstall.error.title")
            alert.informativeText = L10n.text("uninstall.error.message")
            NSApp.activate()
            alert.runModal()
        }
        NSApp.terminate(nil)
    }
}

private let eventLog = Logger(subsystem: "com.myrelaunch.launchpad", category: "events")
private let traceToStderr = ProcessInfo.processInfo.environment["MYRELAUNCH_DEBUG"] != nil

/// Gestures, opening and closing, and trackpad reconnects go to the system
/// log, so a pinch that did nothing can be traced after the fact:
///   log show --last 1d --predicate 'subsystem == "com.myrelaunch.launchpad"'
/// Set MYRELAUNCH_DEBUG=1 to also print them on stderr.
func debugLog(_ s: @autoclosure () -> String) {
    let message = s()
    eventLog.notice("\(message, privacy: .public)")
    guard traceToStderr else { return }
    let ms = Int((CFAbsoluteTimeGetCurrent() * 1000).truncatingRemainder(dividingBy: 100_000))
    FileHandle.standardError.write(String(format: "%05d MyRelaunch: %@\n", ms, message).data(using: .utf8)!)
}
