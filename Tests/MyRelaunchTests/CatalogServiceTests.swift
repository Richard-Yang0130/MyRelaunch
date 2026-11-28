import AppKit
import XCTest
@testable import MyRelaunch

final class CatalogServiceTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories.reversed() {
            try? FileManager.default.removeItem(at: url)
        }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    func testSelectionRetainsLaidOutURLThenUsesLocationAndPathPriority() throws {
        let root = try makeTemporaryDirectory()
        let global = root.appendingPathComponent("Global", isDirectory: true)
        let user = root.appendingPathComponent("User", isDirectory: true)
        let system = root.appendingPathComponent("System", isDirectory: true)
        let policy = CatalogSelectionPolicy(
            applicationsURL: global,
            userApplicationsURL: user,
            systemApplicationsURL: system
        )
        let globalB = makeApplication(path: global.appendingPathComponent("B.app").path)
        let globalA = makeApplication(path: global.appendingPathComponent("A.app").path)
        let userCopy = makeApplication(path: user.appendingPathComponent("User.app").path)
        let systemCopy = makeApplication(path: system.appendingPathComponent("System.app").path)

        var selected = AppCatalogService.selectApplications(
            [systemCopy, userCopy, globalB, globalA],
            policy: policy
        )
        XCTAssertEqual(selected.map(\.url), [globalA.url], "Path order breaks ties inside /Applications")

        selected = AppCatalogService.selectApplications(
            [systemCopy, userCopy, globalB, globalA],
            layoutURLs: [globalA.id: userCopy.url],
            policy: policy
        )
        XCTAssertEqual(selected.map(\.url), [userCopy.url], "A valid laid-out URL outranks location")

        selected = AppCatalogService.selectApplications(
            [systemCopy, userCopy, globalB, globalA],
            layoutURLs: [globalA.id: root.appendingPathComponent("Deleted.app")],
            policy: policy
        )
        XCTAssertEqual(selected.map(\.url), [globalA.url], "A vanished layout URL is ignored")

        selected = AppCatalogService.selectApplications([systemCopy, userCopy], policy: policy)
        XCTAssertEqual(selected.map(\.url), [userCopy.url], "User Applications outranks system copies")
    }

    func testPureIconVersionIsStableAndChangesWithDescriptorOrResource() {
        let icon = CatalogIconResourceVersion(
            path: "Contents/Resources/AppIcon.icns",
            fileSize: 100,
            modificationTime: 200,
            resourceIdentifier: "inode-1"
        )
        let info = CatalogIconResourceVersion(
            path: "Contents/Info.plist",
            fileSize: 20,
            modificationTime: 30
        )
        let first = CatalogVersioning.iconVersion(
            iconDescriptors: ["CFBundleIconFile=AppIcon"],
            resources: [icon, info]
        )
        let reordered = CatalogVersioning.iconVersion(
            iconDescriptors: ["CFBundleIconFile=AppIcon"],
            resources: [info, icon]
        )
        XCTAssertEqual(first, reordered)

        let resized = CatalogIconResourceVersion(
            path: icon.path,
            fileSize: 101,
            modificationTime: icon.modificationTime,
            resourceIdentifier: icon.resourceIdentifier
        )
        XCTAssertNotEqual(first, CatalogVersioning.iconVersion(
            iconDescriptors: ["CFBundleIconFile=AppIcon"],
            resources: [info, resized]
        ))
        XCTAssertNotEqual(first, CatalogVersioning.iconVersion(
            iconDescriptors: ["CFBundleIconFile=OtherIcon"],
            resources: [info, icon]
        ))
    }

    func testTemporaryBundleReadsLocalizedNameMetadataAndChangesIconVersion() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root)
        let request = makeScanRequest(roots: [root])

        let first = try requireApplications(CatalogFileScanner.scan(request))
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].name, "本地化名称")
        XCTAssertEqual(first[0].bundleIdentifier, "com.example.sample")
        XCTAssertEqual(first[0].url, appURL.resolvingSymlinksInPath())
        XCTAssertEqual(first[0].category, "Developer Tools")
        XCTAssertEqual(first[0].metadata.shortVersionString, "1.2.3")
        XCTAssertEqual(first[0].metadata.buildVersion, "42")
        XCTAssertEqual(first[0].metadata.executableName, "SampleExecutable")
        XCTAssertEqual(first[0].metadata.categoryIdentifier, "public.app-category.developer-tools")
        XCTAssertEqual(first[0].metadata.minimumSystemVersion, "14.0")
        XCTAssertNotEqual(first[0].iconVersion, .empty)

        let iconURL = appURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        try Data("replacement icon with different content".utf8).write(to: iconURL)
        let second = try requireApplications(CatalogFileScanner.scan(request))
        XCTAssertNotEqual(first[0].iconVersion, second[0].iconVersion)
    }

    func testScannerDistinguishesEmptyMissingAndFailedDirectories() throws {
        let root = try makeTemporaryDirectory()
        let empty = root.appendingPathComponent("Empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

        XCTAssertTrue(try requireApplications(CatalogFileScanner.scan(makeScanRequest(roots: [empty]))).isEmpty)
        XCTAssertTrue(try requireApplications(CatalogFileScanner.scan(makeScanRequest(
            roots: [root.appendingPathComponent("Missing", isDirectory: true)]
        ))).isEmpty)

        let notADirectory = root.appendingPathComponent("File")
        try Data("not a directory".utf8).write(to: notADirectory)
        guard case .failure(let failures) = CatalogFileScanner.scan(makeScanRequest(roots: [notADirectory])) else {
            return XCTFail("A directory enumeration error must not become an empty catalog")
        }
        XCTAssertEqual(failures.map(\.url), [notADirectory])
    }

    func testOnlyLatestGenerationCanCommitEvenWhenOldScanFinishesLast() throws {
        let root = try makeTemporaryDirectory()
        let firstStarted = expectation(description: "first scan started")
        let firstCompletion = expectation(description: "first scan superseded")
        let secondCompletion = expectation(description: "second scan committed")
        let releaseFirst = DispatchSemaphore(value: 0)

        let service = AppCatalogService(
            roots: [root],
            selectionPolicy: policy(root: root),
            callbackQueue: nil,
            scanner: { request in
                XCTAssertFalse(Thread.isMainThread, "Catalog scanning must run in the background")
                if request.generation == 1 {
                    firstStarted.fulfill()
                    _ = releaseFirst.wait(timeout: .now() + 2)
                }
                return .success([self.makeApplication(
                    id: "com.example.generation",
                    path: root.appendingPathComponent("Generation\(request.generation).app").path
                )])
            }
        )

        service.refresh { result in
            guard case .superseded(let generation) = result, generation == 1 else {
                return XCTFail("The late first result must be superseded")
            }
            firstCompletion.fulfill()
        }
        wait(for: [firstStarted], timeout: 1)

        service.refresh { result in
            guard case .committed(let snapshot) = result else {
                return XCTFail("The newest complete scan must commit")
            }
            XCTAssertEqual(snapshot.generation, 2)
            XCTAssertEqual(snapshot.applications[0].name, "Generation2")
            secondCompletion.fulfill()
        }
        wait(for: [secondCompletion], timeout: 1)
        releaseFirst.signal()
        wait(for: [firstCompletion], timeout: 1)

        XCTAssertEqual(service.currentGeneration, 2)
        XCTAssertEqual(service.currentSnapshot?.generation, 2)
        XCTAssertEqual(service.currentSnapshot?.applications[0].name, "Generation2")
        XCTAssertTrue(AppCatalogService.canCommit(generation: 2, latestGeneration: 2))
        XCTAssertFalse(AppCatalogService.canCommit(generation: 1, latestGeneration: 2))
    }

    func testFailedRefreshRetainsLastGoodSnapshot() throws {
        let root = try makeTemporaryDirectory()
        let committed = expectation(description: "initial snapshot")
        let failed = expectation(description: "failed refresh")
        let original = makeApplication(path: root.appendingPathComponent("Original.app").path)
        let service = AppCatalogService(
            roots: [root],
            selectionPolicy: policy(root: root),
            callbackQueue: nil,
            scanner: { request in
                if request.generation == 1 { return .success([original]) }
                return .failure([CatalogRootFailure(url: root, message: "injected read failure")])
            }
        )

        service.refresh { result in
            guard case .committed(let snapshot) = result else { return XCTFail("Expected initial commit") }
            XCTAssertEqual(snapshot.applications, [original])
            committed.fulfill()
        }
        wait(for: [committed], timeout: 1)

        service.refresh { result in
            guard case .failed(let failure) = result else { return XCTFail("Expected a distinct failure") }
            XCTAssertEqual(failure.generation, 2)
            XCTAssertEqual(failure.failures.count, 1)
            failed.fulfill()
        }
        wait(for: [failed], timeout: 1)

        XCTAssertEqual(service.currentSnapshot?.generation, 1)
        XCTAssertEqual(service.currentSnapshot?.applications, [original])
        XCTAssertEqual(service.currentGeneration, 2)
    }

    func testScanEventsPublishesSuccessfulEmptySnapshot() async throws {
        let root = try makeTemporaryDirectory()
        let service = AppCatalogService(
            roots: [root],
            selectionPolicy: policy(root: root),
            callbackQueue: nil,
            scanner: { _ in .success([]) }
        )
        let received = expectation(description: "AsyncStream snapshot")
        let events = service.scanEvents()
        let task = Task {
            for await event in events {
                guard case .success(let snapshot) = event else {
                    XCTFail("Expected success, not failure")
                    continue
                }
                XCTAssertEqual(snapshot.generation, 1)
                XCTAssertTrue(snapshot.applications.isEmpty)
                received.fulfill()
                break
            }
        }

        service.refresh()
        await fulfillment(of: [received], timeout: 1)
        task.cancel()
    }

    func testIconEventsPublishesCompletedBitmap() async throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root)
        let service = CatalogIconService(callbackQueue: nil) { _ in Self.makeSourceImage() }
        let received = expectation(description: "AsyncStream icon")
        let events = service.iconEvents()
        let task = Task {
            for await event in events {
                guard case .loaded(let icon, let cacheHit) = event else {
                    XCTFail("Expected a rendered icon")
                    continue
                }
                XCTAssertEqual(icon.pixelSize, 256)
                XCTAssertFalse(cacheHit)
                received.fulfill()
                break
            }
        }

        service.requestIcon(for: makeApplication(path: appURL.path))
        await fulfillment(of: [received], timeout: 2)
        task.cancel()
    }

    func testIconMissRendersOffMainAt256PixelsAndVersionMissReloads() throws {
        let root = try makeTemporaryDirectory()
        let appURL = try makeAppBundle(in: root)
        let recorder = IconLoadRecorder()
        let service = CatalogIconService(callbackQueue: nil) { url in
            recorder.begin(url.deletingPathExtension().lastPathComponent)
            defer { recorder.end() }
            return Self.makeSourceImage()
        }
        let firstVersion = makeApplication(
            id: "com.example.icons",
            path: appURL.path,
            iconVersion: CatalogIconVersion(rawValue: "icon-v1")
        )
        let firstLoaded = expectation(description: "background icon loaded")
        var loadedIcon: CatalogIcon?

        service.requestIcon(for: firstVersion) { result in
            switch result {
            case .success(let icon): loadedIcon = icon
            case .failure(let error): XCTFail("Unexpected icon error: \(error)")
            }
            firstLoaded.fulfill()
        }
        wait(for: [firstLoaded], timeout: 2)

        XCTAssertFalse(recorder.calledOnMain, "A cache miss must not synchronously ask NSWorkspace on main")
        XCTAssertEqual(recorder.loadCount, 1)
        XCTAssertEqual(loadedIcon?.pixelSize, 256)
        XCTAssertEqual(loadedIcon?.cost, 256 * 256 * 4)
        let bitmap = loadedIcon?.image.representations.compactMap { $0 as? NSBitmapImageRep }.first
        XCTAssertEqual(bitmap?.pixelsWide, 256)
        XCTAssertEqual(bitmap?.pixelsHigh, 256)
        XCTAssertNotNil(service.cachedImage(for: firstVersion))
        XCTAssertEqual(service.totalCostLimit, 64 * 1024 * 1024)

        let cacheHit = expectation(description: "same version cache hit")
        service.requestIcon(for: firstVersion) { result in
            if case .failure(let error) = result { XCTFail("Unexpected cache error: \(error)") }
            cacheHit.fulfill()
        }
        wait(for: [cacheHit], timeout: 1)
        XCTAssertEqual(recorder.loadCount, 1)

        let secondVersion = CatalogApplication(
            id: firstVersion.id,
            name: firstVersion.name,
            url: firstVersion.url,
            sourceURL: firstVersion.sourceURL,
            category: firstVersion.category,
            isApple: firstVersion.isApple,
            isUtility: firstVersion.isUtility,
            metadata: firstVersion.metadata,
            iconVersion: CatalogIconVersion(rawValue: "icon-v2")
        )
        let reloaded = expectation(description: "new icon version loaded")
        service.requestIcon(for: secondVersion) { result in
            if case .failure(let error) = result { XCTFail("Unexpected reload error: \(error)") }
            reloaded.fulfill()
        }
        wait(for: [reloaded], timeout: 2)
        XCTAssertEqual(recorder.loadCount, 2)
        XCTAssertNil(service.cachedIcon(for: firstVersion), "The replaced version is actively removed")
        XCTAssertNotNil(service.cachedIcon(for: secondVersion))
    }

    func testQueuedVisibleIconOutranksBackgroundAndConcurrencyIsBounded() throws {
        let root = try makeTemporaryDirectory()
        let recorder = IconLoadRecorder()
        let blockerStarted = expectation(description: "blocker is rendering")
        let releaseBlocker = DispatchSemaphore(value: 0)
        let allLoaded = expectation(description: "all icons loaded")
        allLoaded.expectedFulfillmentCount = 4
        let service = CatalogIconService(
            maximumConcurrentLoads: 1,
            callbackQueue: nil,
            iconProvider: { url in
                let id = url.deletingPathExtension().lastPathComponent
                recorder.begin(id)
                if id == "Blocker" {
                    blockerStarted.fulfill()
                    _ = releaseBlocker.wait(timeout: .now() + 2)
                }
                defer { recorder.end() }
                return Self.makeSourceImage()
            }
        )
        let blocker = makeApplication(id: "blocker", path: root.appendingPathComponent("Blocker.app").path)
        let lowA = makeApplication(id: "low-a", path: root.appendingPathComponent("LowA.app").path)
        let lowB = makeApplication(id: "low-b", path: root.appendingPathComponent("LowB.app").path)
        let visible = makeApplication(id: "visible", path: root.appendingPathComponent("Visible.app").path)
        let completion: CatalogIconService.Completion = { result in
            if case .failure(let error) = result { XCTFail("Unexpected icon error: \(error)") }
            allLoaded.fulfill()
        }

        service.requestIcon(for: blocker, priority: .background, completion: completion)
        wait(for: [blockerStarted], timeout: 1)
        service.requestIcon(for: lowA, priority: .background, completion: completion)
        service.requestIcon(for: lowB, priority: .background, completion: completion)
        service.requestIcon(for: visible, priority: .background, completion: completion)
        service.updateVisibleIDs([visible.id])
        releaseBlocker.signal()

        wait(for: [allLoaded], timeout: 3)
        XCTAssertEqual(recorder.order.first, "Blocker")
        XCTAssertEqual(recorder.order.dropFirst().first, "Visible")
        XCTAssertEqual(recorder.maximumActive, 1)
    }

    // MARK: Fixtures

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatalogServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryDirectories.append(url)
        return url
    }

    private func policy(root: URL) -> CatalogSelectionPolicy {
        CatalogSelectionPolicy(
            applicationsURL: root.appendingPathComponent("Global", isDirectory: true),
            userApplicationsURL: root.appendingPathComponent("User", isDirectory: true),
            systemApplicationsURL: root.appendingPathComponent("System", isDirectory: true)
        )
    }

    private func makeScanRequest(roots: [URL]) -> CatalogScanRequest {
        let root = roots[0]
        return CatalogScanRequest(
            generation: 1,
            roots: roots,
            preferredLayoutURLs: [:],
            selectionPolicy: policy(root: root.deletingLastPathComponent()),
            excludedBundleIdentifier: nil
        )
    }

    private func makeApplication(
        id: String = "com.example.same",
        path: String,
        iconVersion: CatalogIconVersion = .empty
    ) -> CatalogApplication {
        let url = URL(fileURLWithPath: path)
        return CatalogApplication(
            id: id,
            name: url.deletingPathExtension().lastPathComponent,
            url: url,
            metadata: CatalogBundleMetadata(identifier: id),
            iconVersion: iconVersion
        )
    }

    private func makeAppBundle(in root: URL) throws -> URL {
        let app = root.appendingPathComponent("DiskName.app")
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.sample",
            "CFBundleDisplayName": "UnlocalizedName",
            "CFBundleName": "BundleName",
            "CFBundleDevelopmentRegion": "en",
            "CFBundleLocalizations": ["en"],
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "42",
            "CFBundleExecutable": "SampleExecutable",
            "LSApplicationCategoryType": "public.app-category.developer-tools",
            "LSMinimumSystemVersion": "14.0",
            "CFBundleIconFile": "AppIcon",
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let english = resources.appendingPathComponent("en.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: english, withIntermediateDirectories: true)
        let localizedStrings = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "本地化名称"],
            format: .xml,
            options: 0
        )
        try localizedStrings.write(to: english.appendingPathComponent("InfoPlist.strings"))
        try Data("first icon".utf8).write(to: resources.appendingPathComponent("AppIcon.icns"))
        return app
    }

    private func requireApplications(
        _ result: CatalogScannerResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> [CatalogApplication] {
        switch result {
        case .success(let applications): return applications
        case .failure(let failures):
            XCTFail("Unexpected scan failures: \(failures)", file: file, line: line)
            return []
        }
    }

    private static func makeSourceImage() -> NSImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let cgImage = context.makeImage()!
        return NSImage(cgImage: cgImage, size: NSSize(width: 32, height: 32))
    }
}

private final class IconLoadRecorder {
    private let lock = NSLock()
    private var active = 0
    private var loads = 0
    private var ids: [String] = []
    private var usedMainThread = false
    private var peakActive = 0

    var loadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return loads
    }

    var order: [String] {
        lock.lock()
        defer { lock.unlock() }
        return ids
    }

    var calledOnMain: Bool {
        lock.lock()
        defer { lock.unlock() }
        return usedMainThread
    }

    var maximumActive: Int {
        lock.lock()
        defer { lock.unlock() }
        return peakActive
    }

    func begin(_ id: String) {
        lock.lock()
        active += 1
        loads += 1
        ids.append(id)
        usedMainThread = usedMainThread || Thread.isMainThread
        peakActive = max(peakActive, active)
        lock.unlock()
    }

    func end() {
        lock.lock()
        active -= 1
        lock.unlock()
    }
}
