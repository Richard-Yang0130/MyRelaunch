import AppKit
import XCTest
@testable import MyRelaunch

final class RelaunchModelIntegrationTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDownWithError() throws {
        for directory in directories {
            try? FileManager.default.removeItem(at: directory)
        }
        directories.removeAll()
        try super.tearDownWithError()
    }

    @MainActor
    func testLaunchFailurePreservesSearchAndRetrySuccessDismisses() async throws {
        let application = makeCatalogApplication(id: "com.example.focus", name: "Focus", index: 0)
        let launcher = TestApplicationLauncher()
        let model = try makeModel(applications: [application], launcher: launcher)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 1 }
        model.setQuery("Foc")
        XCTAssertEqual(model.results.map(\.id), [application.id])
        model.selectSearchResult(at: 0)

        model.launch(application.appInfo)
        XCTAssertEqual(launcher.requests.count, 1)
        XCTAssertFalse(model.isHiding, "The panel must not dismiss before NSWorkspace accepts the launch")
        launcher.complete(at: 0, result: .failure(TestError.launchFailed))
        await waitUntil { model.alert != nil }

        XCTAssertEqual(model.query, "Foc")
        XCTAssertEqual(model.results.map(\.id), [application.id])
        XCTAssertEqual(model.selection, 0)
        XCTAssertFalse(model.isHiding)
        XCTAssertEqual(model.alert?.retryApplication?.id, application.id)

        model.retryFailedLaunch()
        XCTAssertEqual(launcher.requests.count, 2)
        launcher.complete(at: 1, result: .success(()))
        await waitUntil { model.visibility == .hidden }
        XCTAssertNil(model.alert)
        XCTAssertTrue(model.query.isEmpty, "A successful launch dismisses the session normally")
    }

    @MainActor
    func testSearchArrowsMoveOneResultAcrossPageBoundaryAndWrap() async throws {
        let applications = (0..<20).map {
            makeCatalogApplication(id: String(format: "com.example.%02d", $0), name: "Application \($0)", index: $0)
        }
        let model = try makeModel(applications: applications)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == applications.count }
        model.setQuery("Application")
        XCTAssertEqual(model.results.count, 20)
        XCTAssertEqual(model.lastAccessibilityAnnouncement, L10n.searchResults(20))
        XCTAssertEqual(model.selection, 0)

        let down = try XCTUnwrap(makeKey(keyCode: 125, characters: "\u{F702}"))
        for expected in 1..<20 {
            XCTAssertTrue(model.handleKey(down))
            XCTAssertEqual(model.search.page * model.capacity + (model.selection ?? -1), expected)
        }
        XCTAssertEqual(model.search.page, 1)
        XCTAssertEqual(model.selection, 1)

        model.selectSearchResult(at: 0)
        let up = try XCTUnwrap(makeKey(keyCode: 126, characters: "\u{F700}"))
        XCTAssertTrue(model.handleKey(up))
        XCTAssertEqual(model.search.page * model.capacity + (model.selection ?? -1), 19)

        let pageBeforeWheel = model.search.page
        let cgWheel = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: 1,
            wheel2: 0,
            wheel3: 0
        ))
        let wheel = try XCTUnwrap(NSEvent(cgEvent: cgWheel))
        XCTAssertFalse(model.handleScroll(wheel), "Search scrolling belongs to the result ScrollView")
        XCTAssertEqual(model.search.page, pageBeforeWheel)
    }

    @MainActor
    func testVisibleIconsUseServiceWithoutFullCatalogPrewarm() async throws {
        let applications = (0..<20).map {
            makeCatalogApplication(id: String(format: "com.example.icon.%02d", $0), name: "Icon \($0)", index: $0)
        }
        let recorder = IconProviderRecorder()
        let model = try makeModel(applications: applications, iconProvider: { url in
            recorder.load(url)
            return Self.makeIcon()
        })
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == applications.count }
        await waitUntil { recorder.count == 18 }
        XCTAssertEqual(recorder.count, 18, "Only the first 6×3 page should be requested initially")
        await waitUntil { model.iconImage(for: applications[0].id) != nil }

        model.setPage(1, ctx: .main, animated: false)
        await waitUntil { recorder.count == 20 }
        XCTAssertEqual(recorder.count, 20)
        XCTAssertNil(model.iconImage(for: applications[0].id), "Non-visible view images are released")
    }

    @MainActor
    func testBackgroundStartupPreloadsOnlyTheFirstPage() async throws {
        let apps = (0..<20).map {
            makeCatalogApplication(id: "app.\($0)", name: String(format: "App %02d", $0), index: $0)
        }
        let directory = try makeDirectory()
        let recorder = IconProviderRecorder()
        let iconService = CatalogIconService(callbackQueue: nil, iconProvider: { url in
            recorder.load(url)
            return Self.makeIcon()
        })
        let model = RelaunchModel(
            repository: LayoutRepository(directory: directory),
            catalogService: AppCatalogService(roots: [directory], callbackQueue: nil, scanner: { _ in .success(apps) }),
            iconService: iconService
        )
        model.bootstrap()
        await waitUntil { model.catalog.count == apps.count }
        await waitUntil { apps.prefix(18).allSatisfy { iconService.cachedImage(for: $0) != nil } }
        XCTAssertEqual(model.visibility, .hidden)
        XCTAssertEqual(recorder.count, 18)

        model.prepareToShow()
        XCTAssertTrue(apps.prefix(18).allSatisfy { model.iconImage(for: $0.id) != nil })
        XCTAssertEqual(recorder.count, 18)
    }

    @MainActor
    func testWarmReopenShowsCachedIconsImmediately() async throws {
        let app = makeCatalogApplication(id: "com.example.warm", name: "Warm", index: 0)
        let model = try makeModel(applications: [app])
        model.prepareToShow()
        await waitUntil { model.iconImage(for: app.id) != nil }

        model.hideNow()
        XCTAssertNil(model.iconImage(for: app.id))
        model.prepareToShow()
        XCTAssertNotNil(model.iconImage(for: app.id))
    }

    @MainActor
    func testRealIconRemainsUntilWindowIsOrderedOut() async throws {
        let app = makeCatalogApplication(id: "com.example.fade", name: "Fade", index: 0)
        let model = try makeModel(applications: [app])
        let opening = model.prepareToShow()
        model.animateIn(opening)
        await waitUntil { model.visibility == .visible && model.iconImage(for: app.id) != nil }
        let icon = try XCTUnwrap(model.iconImage(for: app.id))
        var imageAtOrderOut: NSImage?
        model.onHide = { [weak model] in imageAtOrderOut = model?.iconImage(for: app.id) }

        model.hide()
        await waitUntil { model.visibility == .hidden }

        XCTAssertTrue(imageAtOrderOut === icon, "The last visible frame must still have the real icon")
        XCTAssertNil(model.iconImage(for: app.id), "View images can be released once hidden")
    }

    @MainActor
    func testReopeningUsesCatalogAndStillAppliesUpdatesWhileHidden() async throws {
        let app = makeCatalogApplication(id: "com.example.warm", name: "Warm", index: 0)
        let installedLater = makeCatalogApplication(id: "com.example.later", name: "Later", index: 1)
        let directory = try makeDirectory()
        let service = AppCatalogService(roots: [directory], callbackQueue: nil, scanner: { request in
            .success(request.generation == 1 ? [app] : [app, installedLater])
        })
        let model = RelaunchModel(repository: LayoutRepository(directory: directory), catalogService: service)

        model.prepareToShow()
        model.hideNow()
        await waitUntil { model.catalog[app.id] != nil }
        model.prepareToShow()
        XCTAssertEqual(service.currentGeneration, 1)

        model.hideNow()
        model.refreshCatalog()
        await waitUntil { model.catalog[installedLater.id] != nil }
        model.prepareToShow()
        XCTAssertEqual(service.currentGeneration, 2)
    }

    @MainActor
    func testCancelledSwipeAndSearchTransitionRestoreCurrentPage() async throws {
        let apps = (0..<20).map { makeCatalogApplication(id: "app.\($0)", name: "Application \($0)", index: $0) }
        let model = try makeModel(applications: apps)
        model.accessibilityReduceMotion = true
        model.prepareToShow()
        await waitUntil { model.catalog.count == apps.count }

        func scroll(_ phase: NSEvent.Phase, cgPhase: Int64, delta: Int32 = 0) throws {
            let event = try XCTUnwrap(CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: delta, wheel2: 0, wheel3: 0
            ))
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: cgPhase)
            let scroll = try XCTUnwrap(NSEvent(cgEvent: event))
            XCTAssertEqual(scroll.phase, phase)
            XCTAssertTrue(model.handleScroll(scroll))
        }

        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: -400)
        XCTAssertGreaterThan(model.main.position, 0)
        try scroll(.cancelled, cgPhase: 8)
        XCTAssertEqual(model.main.page, 0)
        XCTAssertEqual(model.main.position, 0)

        model.setPage(0, ctx: .main, animated: false)
        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: -400)
        model.setQuery("Application")
        model.setQuery("")
        try scroll(.ended, cgPhase: 4)
        XCTAssertEqual(model.main.page, 0)
        XCTAssertEqual(model.main.position, 0)

        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: -400)
        try scroll(.ended, cgPhase: 4)
        XCTAssertEqual(model.main.page, 1)
        XCTAssertEqual(model.main.position, 1)
    }

    @MainActor
    func testTrackpadDirectionsAndBoundaryVisibilityUseContinuousPosition() async throws {
        let apps = (0..<40).map { makeCatalogApplication(id: "scroll.\($0)", name: "Application \($0)", index: $0) }
        let model = try makeModel(applications: apps)
        model.accessibilityReduceMotion = true
        model.prepareToShow()
        await waitUntil { model.catalog.count == apps.count }

        func scroll(_ phase: NSEvent.Phase, cgPhase: Int64, delta: Int32 = 0) throws {
            let event = try XCTUnwrap(CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                wheel1: delta, wheel2: 0, wheel3: 0
            ))
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: cgPhase)
            let scroll = try XCTUnwrap(NSEvent(cgEvent: event))
            XCTAssertEqual(scroll.phase, phase)
            XCTAssertTrue(model.handleScroll(scroll))
        }

        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: -400)
        XCTAssertGreaterThan(model.main.position, 0)
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: model.main.position, count: 3), [0, 1])
        try scroll(.ended, cgPhase: 4)
        XCTAssertEqual(model.main.page, 1)
        XCTAssertEqual(model.main.position, 1)

        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: 400)
        XCTAssertLessThan(model.main.position, 1)
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: model.main.position, count: 3), [0, 1])
        try scroll(.ended, cgPhase: 4)
        XCTAssertEqual(model.main.page, 0)
        XCTAssertEqual(model.main.position, 0)

        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: 400)
        XCTAssertLessThan(model.main.position, 0)
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: model.main.position, count: 3), [0])
        try scroll(.ended, cgPhase: 4)
        XCTAssertEqual(model.main.position, 0)

        model.setPage(2, ctx: .main, animated: false)
        try scroll(.began, cgPhase: 1)
        try scroll(.changed, cgPhase: 2, delta: -400)
        XCTAssertGreaterThan(model.main.position, 2)
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: model.main.position, count: 3), [2])
        try scroll(.ended, cgPhase: 4)
        XCTAssertEqual(model.main.page, 2)
        XCTAssertEqual(model.main.position, 2)
    }

    @MainActor
    func testMouseWheelAndCommandArrowsSharePagerPosition() async throws {
        let apps = (0..<20).map { makeCatalogApplication(id: "wheel.\($0)", name: "Application \($0)", index: $0) }
        let model = try makeModel(applications: apps)
        model.accessibilityReduceMotion = true
        model.prepareToShow()
        await waitUntil { model.catalog.count == apps.count }

        func wheel(_ delta: Int32, timestamp: TimeInterval) throws {
            let event = try XCTUnwrap(CGEvent(
                scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                wheel1: delta, wheel2: 0, wheel3: 0
            ))
            event.timestamp = UInt64(timestamp * 1_000_000_000)
            let wheel = try XCTUnwrap(NSEvent(cgEvent: event))
            XCTAssertFalse(wheel.hasPreciseScrollingDeltas)
            XCTAssertTrue(model.handleScroll(wheel))
        }

        try wheel(-1, timestamp: 1)
        XCTAssertEqual(model.main.page, 1)
        XCTAssertEqual(model.main.position, 1)

        let left = try XCTUnwrap(makeKey(keyCode: 123, characters: "\u{F702}", modifiers: [.command]))
        XCTAssertTrue(model.handleKey(left))
        XCTAssertEqual(model.main.page, 0)
        XCTAssertEqual(model.main.position, 0)

        let right = try XCTUnwrap(makeKey(keyCode: 124, characters: "\u{F703}", modifiers: [.command]))
        XCTAssertTrue(model.handleKey(right))
        XCTAssertEqual(model.main.page, 1)
        XCTAssertEqual(model.main.position, 1)

        try wheel(1, timestamp: 2)
        XCTAssertEqual(model.main.page, 0)
        XCTAssertEqual(model.main.position, 0)
    }

    @MainActor
    func testFailedRefreshRetainsCatalogPagesAndDurableLayout() async throws {
        let application = makeCatalogApplication(id: "com.example.stable", name: "Stable", index: 0)
        let directory = try makeDirectory()
        let repository = LayoutRepository(directory: directory)
        let service = AppCatalogService(roots: [directory], callbackQueue: nil, scanner: { request in
            if request.generation == 1 { return .success([application]) }
            return .failure([CatalogRootFailure(url: directory, message: "injected failure")])
        })
        let model = RelaunchModel(
            repository: repository,
            catalogService: service,
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in Self.makeIcon() }),
            launcher: TestApplicationLauncher()
        )
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 1 }
        let originalPages = model.pages
        let initialFinishError = await model.finishPersistence()
        XCTAssertNil(initialFinishError)
        let primary = directory.appendingPathComponent("layout.json")
        let originalData = try Data(contentsOf: primary)

        model.refreshCatalog()
        await waitUntil { model.alert?.title == L10n.text("error.scan.title") }
        XCTAssertEqual(model.catalog[application.id]?.name, application.name)
        XCTAssertEqual(model.pages, originalPages)
        let failedRefreshFinishError = await model.finishPersistence()
        XCTAssertNil(failedRefreshFinishError)
        XCTAssertEqual(try Data(contentsOf: primary), originalData)
    }

    @MainActor
    func testFinishSubmitsLatestEditWithoutWaitingForDebounce() async throws {
        let directory = try makeDirectory()
        let repository = LayoutRepository(directory: directory)
        let model = try makeModel(repository: repository, applications: [])
        let folder = Folder(name: "Before", apps: ["a"])
        model.pages = [[.folder(folder)]]
        model.renameFolder(folder.id, to: "Intermediate")
        model.renameFolder(folder.id, to: "  Latest  ")

        let finishError = await model.finishPersistence()
        XCTAssertNil(finishError)
        let reader = LayoutRepository(directory: directory)
        let loaded = try await reader.load()
        guard case .folder(let savedFolder) = loaded?.snapshot.pages[0][0] else {
            return XCTFail("Expected the latest renamed folder")
        }
        XCTAssertEqual(savedFolder.name, "Latest")
        XCTAssertEqual(loaded?.snapshot.revision, 1)
    }

    @MainActor
    func testFolderKeyboardCrossesPagesActivatesAndRestoresSourceFocus() async throws {
        let applications = (0..<13).map {
            makeCatalogApplication(id: "com.example.folder.\($0)", name: "Folder App \($0)", index: $0)
        }
        let launcher = TestApplicationLauncher()
        let model = try makeModel(applications: applications, launcher: launcher)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == applications.count }
        let folder = Folder(name: "Work", apps: applications.map(\.id))
        model.pages = [[.folder(folder)]]
        model.openFolder(folder.id)

        let right = try XCTUnwrap(makeKey(keyCode: 124, characters: "\u{F703}"))
        let down = try XCTUnwrap(makeKey(keyCode: 125, characters: "\u{F701}"))
        XCTAssertTrue(model.handleKey(right))
        XCTAssertEqual(model.selection, 1)
        XCTAssertTrue(model.handleKey(down))
        XCTAssertEqual(model.selection, 5, "Folder navigation uses the folder's four columns")

        model.selection = 11
        XCTAssertTrue(model.handleKey(right))
        XCTAssertEqual(model.folderPager.page, 1)
        XCTAssertEqual(model.selection, 0)

        let returnKey = try XCTUnwrap(makeKey(keyCode: 36, characters: "\r"))
        XCTAssertTrue(model.handleKey(returnKey))
        XCTAssertEqual(launcher.requests.last?.app.id, applications[12].id)

        model.keyboardFocusDidChange(.entry(Entry.app(applications[12].id).id), focused: true)
        let requestCount = launcher.requests.count
        XCTAssertFalse(model.handleKey(returnKey), "The focused cell owns Return instead of the global router")
        XCTAssertEqual(launcher.requests.count, requestCount)
        model.keyboardFocusDidChange(.entry(Entry.app(applications[12].id).id), focused: false)

        model.closeFolder()
        XCTAssertNil(model.openFolderID)
        XCTAssertEqual(model.selection, 0)
        XCTAssertEqual(model.focusRequest?.target, .entry(Entry.folder(folder).id))
    }

    @MainActor
    func testFocusedTextAndPagerControlsKeepTheirKeys() async throws {
        let applications = (0..<3).map {
            makeCatalogApplication(id: "com.example.focus.\($0)", name: "Focus \($0)", index: $0)
        }
        let model = try makeModel(applications: applications)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == applications.count }
        let left = try XCTUnwrap(makeKey(keyCode: 123, characters: "\u{F702}"))
        let down = try XCTUnwrap(makeKey(keyCode: 125, characters: "\u{F701}"))
        let returnKey = try XCTUnwrap(makeKey(keyCode: 36, characters: "\r"))
        let tab = try XCTUnwrap(makeKey(keyCode: 48, characters: "\t"))

        model.keyboardFocusDidChange(.folderName, focused: true)
        XCTAssertFalse(model.handleKey(left))
        XCTAssertFalse(model.handleKey(returnKey))
        model.keyboardFocusDidChange(.folderName, focused: false)
        model.keyboardFocusDidChange(.pageDots, focused: true)
        XCTAssertFalse(model.handleKey(down))
        model.keyboardFocusDidChange(.pageDots, focused: false)
        XCTAssertFalse(model.handleKey(tab))

        model.setQuery("Focus")
        model.keyboardFocusDidChange(.search, focused: true)
        XCTAssertFalse(model.handleKey(left), "Horizontal arrows remain in the search field's caret")
        XCTAssertTrue(model.handleKey(down))
        XCTAssertEqual(model.selection, 1)
    }

    @MainActor
    func testMarkedIMETextIsNotIntercepted() throws {
        let down = try XCTUnwrap(makeKey(keyCode: 125, characters: "文"))
        let model = RelaunchModel()
        XCTAssertTrue(model.handleKey(down), "The same key is routed when no composition is active")
        XCTAssertFalse(model.handleKey(down, hasMarkedText: true), "IME composition bypasses every launcher shortcut")
    }

    @MainActor
    func testAccessibilityValuesAndAlternativeActionAnnouncements() async throws {
        let applications = (0..<14).map {
            makeCatalogApplication(id: "com.example.a11y.\($0)", name: "Accessible App \($0)", index: $0)
        }
        let model = try makeModel(applications: applications)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == applications.count }
        let folder = Folder(name: "Accessible Folder", apps: applications.dropFirst().map(\.id))
        model.pages = [[.app(applications[0].id), .folder(folder)]]

        let appValue = model.accessibilityValue(for: .app(applications[0].id), origin: .main)
        XCTAssertTrue(appValue.contains(L10n.format("accessibility.gridPosition", 1, 1, 2)))
        let folderValue = model.accessibilityValue(for: .folder(folder), origin: .main)
        XCTAssertTrue(folderValue.contains(L10n.applications(13)))
        XCTAssertTrue(folderValue.contains(L10n.format("accessibility.gridPosition", 1, 2, 2)))

        model.openFolder(folder.id)
        let folderAppValue = model.accessibilityValue(for: .app(applications[1].id), origin: .folder(folder.id))
        XCTAssertTrue(folderAppValue.contains(L10n.format("accessibility.itemPosition", 1, 13)))
        model.setPage(1, ctx: .folder, animated: false)
        XCTAssertEqual(model.lastAccessibilityAnnouncement, L10n.page(2, count: 2))
        model.setPage(0, ctx: .folder, animated: false)

        model.removeFromFolder(applications[1].id, folder: folder.id)
        XCTAssertEqual(
            model.lastAccessibilityAnnouncement,
            L10n.format("accessibility.removedFromFolder", applications[1].name, folder.name)
        )
        model.ungroup(folder.id)
        XCTAssertEqual(
            model.lastAccessibilityAnnouncement,
            L10n.format("accessibility.ungroupedFolder", folder.name)
        )
    }

    @MainActor
    func testUninstallAndReinstallRestoresSlotAndAutomaticSaveKeepsRecovery() async throws {
        let applications = (0..<3).map {
            makeCatalogApplication(id: "com.example.recovery.\($0)", name: "Recovery \($0)", index: $0)
        }
        let stub = CatalogApplicationsStub(applications)
        let directory = try makeDirectory()
        let repository = LayoutRepository(directory: directory)
        let service = AppCatalogService(roots: [directory], callbackQueue: nil) { _ in
            .success(stub.applications)
        }
        let model = RelaunchModel(
            repository: repository,
            catalogService: service,
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in Self.makeIcon() }),
            launcher: TestApplicationLauncher()
        )
        model.cols = 2
        model.rows = 1
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 3 }
        let original = [[Entry.app(applications[0].id), .app(applications[1].id)], [.app(applications[2].id)]]
        model.pages = original

        stub.set([applications[0], applications[2]])
        model.refreshCatalog()
        await waitUntil { model.layoutRecovery.applications[applications[1].id] != nil }
        XCTAssertEqual(model.pages, [[.app(applications[0].id)], [.app(applications[2].id)]])
        XCTAssertEqual(model.catalog.count, 2)
        XCTAssertEqual(model.layoutRecovery.applications[applications[1].id]?.container, .main(page: 0))

        // Let the ordinary 500 ms auto-save run, rather than relying on finish.
        try await Task.sleep(nanoseconds: 750_000_000)
        _ = try await repository.flush()
        let whileMissing = try await LayoutRepository(directory: directory).load()
        XCTAssertEqual(
            whileMissing?.snapshot.recovery.applications[applications[1].id],
            model.layoutRecovery.applications[applications[1].id]
        )
        XCTAssertEqual(whileMissing?.snapshot.preferredURLs[applications[1].id], applications[1].url)

        stub.set(applications)
        model.refreshCatalog()
        await waitUntil { model.pages == original }
        XCTAssertTrue(model.layoutRecovery.applications.isEmpty)
        let finishError = await model.finishPersistence()
        XCTAssertNil(finishError)
        let restored = try await LayoutRepository(directory: directory).load()
        XCTAssertEqual(restored?.snapshot.pages, original)
        XCTAssertTrue(restored?.snapshot.recovery.applications.isEmpty == true)
    }

    @MainActor
    func testReinstallAfterMainLayoutEditInsertsBeforeOriginalSuccessor() async throws {
        let applications = (0..<3).map {
            makeCatalogApplication(id: "com.example.edited.\($0)", name: "Edited \($0)", index: $0)
        }
        let stub = CatalogApplicationsStub(applications)
        let directory = try makeDirectory()
        let service = AppCatalogService(roots: [directory], callbackQueue: nil) { _ in
            .success(stub.applications)
        }
        let model = RelaunchModel(
            repository: LayoutRepository(directory: directory),
            catalogService: service,
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in Self.makeIcon() }),
            launcher: TestApplicationLauncher()
        )
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 3 }
        model.pages = [[.app(applications[0].id), .app(applications[1].id), .app(applications[2].id)]]

        stub.set([applications[0], applications[2]])
        model.refreshCatalog()
        await waitUntil { model.layoutRecovery.applications[applications[1].id] != nil }

        // Commit a real model drag which moves the original successor to front.
        model.dragGesture(
            entry: .app(applications[2].id),
            origin: .main,
            start: model.metrics.iconCenter(1),
            current: model.metrics.iconCenter(1)
        )
        model.drag?.insert = Slot(page: 0, index: 0)
        model.endDrag()
        await waitUntil { model.drag == nil }
        XCTAssertEqual(model.pages, [[.app(applications[2].id), .app(applications[0].id)]])

        stub.set(applications)
        model.refreshCatalog()
        await waitUntil { model.pages == [[.app(applications[1].id), .app(applications[2].id), .app(applications[0].id)]] }
        XCTAssertTrue(model.layoutRecovery.applications.isEmpty)
        let finishError = await model.finishPersistence()
        XCTAssertNil(finishError)
    }

    @MainActor
    func testFolderAppReinstallRestoresAndEmptyFolderClosesWithValidFocus() async throws {
        let applications = (0..<3).map {
            makeCatalogApplication(id: "com.example.folder-recovery.\($0)", name: "Folder Recovery \($0)", index: $0)
        }
        let stub = CatalogApplicationsStub(applications)
        let directory = try makeDirectory()
        let service = AppCatalogService(roots: [directory], callbackQueue: nil) { _ in
            .success(stub.applications)
        }
        let model = RelaunchModel(
            repository: LayoutRepository(directory: directory),
            catalogService: service,
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in Self.makeIcon() }),
            launcher: TestApplicationLauncher()
        )
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 3 }
        let folder = Folder(name: "Recovery", apps: applications.map(\.id))
        model.pages = [[.folder(folder)]]
        model.openFolder(folder.id)

        stub.set([applications[0], applications[2]])
        model.refreshCatalog()
        await waitUntil { Layout.folder(folder.id, in: model.pages)?.apps == [applications[0].id, applications[2].id] }
        XCTAssertEqual(model.layoutRecovery.applications[applications[1].id]?.container, .folder(folder.id))
        XCTAssertEqual(model.openFolderID, folder.id)

        stub.set(applications)
        model.refreshCatalog()
        await waitUntil { Layout.folder(folder.id, in: model.pages)?.apps == applications.map(\.id) }
        XCTAssertEqual(model.openFolderID, folder.id)

        stub.set([])
        model.refreshCatalog()
        await waitUntil { model.openFolderID == nil }
        XCTAssertEqual(model.pages, [[]])
        XCTAssertEqual(model.folderPager.page, 0)
        XCTAssertEqual(model.folderPager.position, 0)
        XCTAssertEqual(model.focusRequest?.target, .search)
        let finishError = await model.finishPersistence()
        XCTAssertNil(finishError)
    }

    @MainActor
    func testRemovingOnlyItemOnSecondFolderPageClampsToFirstPage() async throws {
        let applications = (0..<13).map {
            makeCatalogApplication(id: "com.example.folder-shrink.\($0)", name: "Folder Shrink \($0)", index: $0)
        }
        let model = try makeModel(applications: applications)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 13 }
        let folder = Folder(name: "Thirteen", apps: applications.map(\.id))
        model.pages = [[.folder(folder)]]
        model.openFolder(folder.id)
        model.setPage(1, ctx: .folder, animated: false)
        model.folderPager.trackPosition(1 + 36 / model.folderMetrics(applications.count).pageW)

        model.removeFromFolder(applications[12].id, folder: folder.id)

        XCTAssertEqual(model.openFolderID, folder.id)
        XCTAssertEqual(Layout.folder(folder.id, in: model.pages)?.apps.count, 12)
        XCTAssertEqual(model.folderPager.page, 0)
        XCTAssertEqual(model.folderPager.position, 0)
        XCTAssertEqual(model.pageCount(.folder), 1)
        XCTAssertEqual(model.focusRequest?.target, .entry(Entry.app(applications[0].id).id))
        let finishError = await model.finishPersistence()
        XCTAssertNil(finishError)
    }

    @MainActor
    func testQuickCrossPageDropUsesLatestInsertionSlot() async throws {
        let apps = (0..<22).map {
            makeCatalogApplication(id: "app.\($0)", name: "Application \($0)", index: $0)
        }
        let model = try makeModel(applications: apps)
        model.prepareToShow()
        await waitUntil { model.catalog.count == apps.count }
        model.pages = [apps.prefix(18).map { .app($0.id) }, apps.dropFirst(18).map { .app($0.id) }]

        let entry = Entry.app(apps[0].id)
        let metrics = model.metrics
        let start = metrics.iconCenter(0)
        model.dragGesture(entry: entry, origin: .main, start: start, current: start)
        model.dragMoved(to: CGPoint(x: metrics.W - 1, y: start.y))
        await waitUntil(timeout: 1.5) { model.main.page == 1 }

        let target = metrics.iconCenter(1)
        model.dragMoved(to: CGPoint(x: target.x + metrics.iconSize * 0.4, y: target.y))
        XCTAssertNil(model.drag?.insert, "The drop arrives before the visual insertion delay")
        model.endDrag()

        XCTAssertEqual(model.pages[1][1], entry)
    }

    @MainActor
    func testQuickFolderDropUsesLatestInsertionSlot() async throws {
        let apps = (0..<3).map {
            makeCatalogApplication(id: "app.\($0)", name: "Application \($0)", index: $0)
        }
        let model = try makeModel(applications: apps)
        model.prepareToShow()
        await waitUntil { model.catalog.count == apps.count }
        let folder = Folder(name: "Folder", apps: apps.map(\.id))
        model.pages = [[.folder(folder)]]
        model.openFolder(folder.id)

        let metrics = model.folderMetrics(apps.count)
        let start = metrics.iconCenter(0)
        model.dragGesture(entry: .app(apps[0].id), origin: .folder(folder.id), start: start, current: start)
        model.dragMoved(to: metrics.iconCenter(2))
        XCTAssertEqual(model.drag?.folderInsert, 0, "The preview has not reordered yet")
        model.endDrag()

        XCTAssertEqual(model.openFolder?.apps, [apps[1].id, apps[2].id, apps[0].id])
    }

    @MainActor
    func testFolderInternalEdgeDragPagesContinuouslyAndCancelRestoresSource() async throws {
        let applications = (0..<25).map {
            makeCatalogApplication(id: "com.example.folder-drag.\($0)", name: "Folder Drag \($0)", index: $0)
        }
        let model = try makeModel(applications: applications)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 25 }
        let folder = Folder(name: "Pages", apps: applications.map(\.id))
        model.pages = [[.folder(folder)]]
        model.openFolder(folder.id)
        let mainPage = model.main.page
        let metrics = model.folderMetrics(applications.count)
        let firstCenter = metrics.iconCenter(0)
        model.dragGesture(
            entry: .app(applications[0].id),
            origin: .folder(folder.id),
            start: firstCenter,
            current: firstCenter
        )
        model.dragMoved(to: CGPoint(x: metrics.panelRect.maxX - 1, y: metrics.panelRect.midY))

        await waitUntil(timeout: 1.5) { model.folderPager.page == 1 }
        await waitUntil(timeout: 1.5) { model.folderPager.page == 2 }
        XCTAssertEqual(model.main.page, mainPage, "Folder edge dwell must not move the main pager")
        XCTAssertEqual(model.activeContext, .folder)
        XCTAssertEqual(RelaunchModel.edgePageTarget(currentPage: 2, direction: 1, pageCount: 3), nil)
        XCTAssertEqual(RelaunchModel.edgePageTarget(currentPage: 1, direction: -1, pageCount: 3), 0)

        model.cancelDrag()
        XCTAssertEqual(Layout.folder(folder.id, in: model.pages)?.apps, applications.map(\.id))
        XCTAssertEqual(model.folderPager.page, 0)
        XCTAssertEqual(model.folderPager.position, 0)
        XCTAssertEqual(model.openFolderID, folder.id)
        XCTAssertNil(model.drag)
        let finishError = await model.finishPersistence()
        XCTAssertNil(finishError)
    }

    @MainActor
    func testDelayedLaunchSuccessFromOldSessionCannotHideReopenedSession() async throws {
        let application = makeCatalogApplication(id: "com.example.old-success", name: "Old Success", index: 0)
        let launcher = TestApplicationLauncher()
        let model = try makeModel(applications: [application], launcher: launcher)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 1 }
        model.launch(application.appInfo)
        model.hideNow()
        _ = model.prepareToShow()
        model.setQuery("new session")

        launcher.complete(at: 0, result: .success(()))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.visibility, .presenting)
        XCTAssertFalse(model.isHiding)
        XCTAssertEqual(model.query, "new session")

        model.launch(application.appInfo)
        launcher.complete(at: 1, result: .success(()))
        await waitUntil { model.visibility == .dismissing || model.visibility == .hidden }
        XCTAssertTrue(model.isHiding || model.visibility == .hidden)
    }

    @MainActor
    func testDelayedLaunchFailureFromOldSessionCannotAlertNewSession() async throws {
        let application = makeCatalogApplication(id: "com.example.old-failure", name: "Old Failure", index: 0)
        let launcher = TestApplicationLauncher()
        let model = try makeModel(applications: [application], launcher: launcher)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 1 }
        model.launch(application.appInfo)
        model.hideNow()
        _ = model.prepareToShow()
        model.setQuery("current")

        launcher.complete(at: 0, result: .failure(TestError.launchFailed))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(model.alert)
        XCTAssertEqual(model.query, "current")
        XCTAssertEqual(model.visibility, .presenting)

        model.launch(application.appInfo)
        launcher.complete(at: 1, result: .failure(TestError.launchFailed))
        await waitUntil { model.alert != nil }
        XCTAssertEqual(model.alert?.retryApplication?.id, application.id)
        XCTAssertEqual(model.query, "current")
        XCTAssertFalse(model.isHiding)
    }

    @MainActor
    func testNewLaunchInvalidatesPreviousCallbackInSameSession() async throws {
        let application = makeCatalogApplication(id: "com.example.newest-launch", name: "Newest Launch", index: 0)
        let launcher = TestApplicationLauncher()
        let model = try makeModel(applications: [application], launcher: launcher)
        _ = model.prepareToShow()
        await waitUntil { model.catalog.count == 1 }

        model.launch(application.appInfo)
        model.launch(application.appInfo)
        launcher.complete(at: 0, result: .failure(TestError.launchFailed))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(model.alert)
        XCTAssertFalse(model.isHiding)

        launcher.complete(at: 1, result: .success(()))
        await waitUntil { model.visibility == .dismissing || model.visibility == .hidden }
    }

    @MainActor
    func testPreferredDuplicateBundleURLSurvivesRepositoryRestartAndDrivesFirstScan() async throws {
        let directory = try makeDirectory()
        let id = "com.example.duplicate"
        let preferredDirectory = directory.appendingPathComponent("Preferred", isDirectory: true)
        let fallbackDirectory = directory.appendingPathComponent("Fallback", isDirectory: true)
        let systemDirectory = directory.appendingPathComponent("System", isDirectory: true)
        let preferredURL = preferredDirectory.appendingPathComponent("Copy.app")
        let fallbackURL = fallbackDirectory.appendingPathComponent("Copy.app")
        let preferred = CatalogApplication(
            id: id,
            name: "Preferred",
            url: preferredURL,
            metadata: CatalogBundleMetadata(identifier: id)
        )
        let fallback = CatalogApplication(
            id: id,
            name: "Fallback",
            url: fallbackURL,
            metadata: CatalogBundleMetadata(identifier: id)
        )
        let firstPolicy = CatalogSelectionPolicy(
            applicationsURL: preferredDirectory,
            userApplicationsURL: fallbackDirectory,
            systemApplicationsURL: systemDirectory
        )
        let firstService = AppCatalogService(
            roots: [directory],
            selectionPolicy: firstPolicy,
            callbackQueue: nil
        ) { request in
            .success(AppCatalogService.selectApplications(
                [fallback, preferred],
                layoutURLs: request.preferredLayoutURLs,
                policy: firstPolicy
            ))
        }
        let firstModel = RelaunchModel(
            repository: LayoutRepository(directory: directory),
            catalogService: firstService,
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in Self.makeIcon() }),
            launcher: TestApplicationLauncher()
        )
        _ = firstModel.prepareToShow()
        await waitUntil { firstModel.catalog[id]?.url == preferredURL }
        let firstFinishError = await firstModel.finishPersistence()
        XCTAssertNil(firstFinishError)
        let saved = try await LayoutRepository(directory: directory).load()
        XCTAssertEqual(saved?.snapshot.preferredURLs[id], preferredURL)

        // Reverse location priority. Only the persisted URL can keep Preferred
        // selected on the new repository/model's very first catalog scan.
        let restartedPolicy = CatalogSelectionPolicy(
            applicationsURL: fallbackDirectory,
            userApplicationsURL: preferredDirectory,
            systemApplicationsURL: systemDirectory
        )
        let restartedService = AppCatalogService(
            roots: [directory],
            selectionPolicy: restartedPolicy,
            callbackQueue: nil
        ) { request in
            .success(AppCatalogService.selectApplications(
                [fallback, preferred],
                layoutURLs: request.preferredLayoutURLs,
                policy: restartedPolicy
            ))
        }
        let restartedModel = RelaunchModel(
            repository: LayoutRepository(directory: directory),
            catalogService: restartedService,
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in Self.makeIcon() }),
            launcher: TestApplicationLauncher()
        )
        restartedModel.bootstrap()
        _ = restartedModel.prepareToShow()
        await waitUntil { restartedModel.catalog[id]?.url == preferredURL }
        XCTAssertEqual(restartedModel.catalog[id]?.url, preferredURL)
        XCTAssertEqual(restartedModel.pages, [[.app(id)]])
        XCTAssertEqual(restartedModel.pages[0][0].id, Entry.app(id).id)
        let restartedFinishError = await restartedModel.finishPersistence()
        XCTAssertNil(restartedFinishError)
    }

    // MARK: Fixtures

    @MainActor
    private func makeModel(
        repository: LayoutRepository? = nil,
        applications: [CatalogApplication],
        launcher: AppLaunching? = nil,
        iconProvider: ((URL) -> NSImage?)? = nil
    ) throws -> RelaunchModel {
        let directory = try makeDirectory()
        let service = AppCatalogService(
            roots: [directory],
            callbackQueue: nil,
            scanner: { _ in .success(applications) }
        )
        return RelaunchModel(
            repository: repository ?? LayoutRepository(directory: directory),
            catalogService: service,
            iconService: CatalogIconService(
                callbackQueue: nil,
                iconProvider: iconProvider ?? { _ in Self.makeIcon() }
            ),
            launcher: launcher ?? TestApplicationLauncher()
        )
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelaunchModelIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return url
    }

    private func makeCatalogApplication(id: String, name: String, index: Int) -> CatalogApplication {
        CatalogApplication(
            id: id,
            name: name,
            url: URL(fileURLWithPath: "/tmp/\(id).app"),
            metadata: CatalogBundleMetadata(identifier: id),
            iconVersion: CatalogIconVersion(rawValue: "icon-\(index)")
        )
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "Condition was not satisfied before timeout", file: file, line: line)
    }

    private func makeKey(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
    }

    private static func makeIcon() -> NSImage {
        let context = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 16 * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: 16, height: 16))
    }
}

private enum TestError: Error {
    case launchFailed
}

@MainActor
private final class TestApplicationLauncher: AppLaunching {
    struct Request {
        let app: AppInfo
        let completion: (Result<Void, Error>) -> Void
    }

    private(set) var requests: [Request] = []

    func launch(_ app: AppInfo, completion: @escaping (Result<Void, Error>) -> Void) {
        requests.append(Request(app: app, completion: completion))
    }

    func complete(at index: Int, result: Result<Void, Error>) {
        requests[index].completion(result)
    }
}

private final class CatalogApplicationsStub {
    private let lock = NSLock()
    private var stored: [CatalogApplication]

    init(_ applications: [CatalogApplication]) {
        stored = applications
    }

    var applications: [CatalogApplication] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ applications: [CatalogApplication]) {
        lock.lock()
        stored = applications
        lock.unlock()
    }
}

private final class IconProviderRecorder {
    private let lock = NSLock()
    private var loads = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return loads
    }

    func load(_ url: URL) {
        lock.lock()
        loads += 1
        lock.unlock()
    }
}
