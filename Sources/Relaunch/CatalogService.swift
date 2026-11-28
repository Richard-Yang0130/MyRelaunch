import AppKit
import Foundation

// MARK: - Immutable catalog values

struct CatalogBundleMetadata: Hashable {
    let identifier: String?
    let displayName: String?
    let bundleName: String?
    let shortVersionString: String?
    let buildVersion: String?
    let executableName: String?
    let categoryIdentifier: String?
    let minimumSystemVersion: String?
    let iconFile: String?
    let iconName: String?

    init(
        identifier: String? = nil,
        displayName: String? = nil,
        bundleName: String? = nil,
        shortVersionString: String? = nil,
        buildVersion: String? = nil,
        executableName: String? = nil,
        categoryIdentifier: String? = nil,
        minimumSystemVersion: String? = nil,
        iconFile: String? = nil,
        iconName: String? = nil
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.bundleName = bundleName
        self.shortVersionString = shortVersionString
        self.buildVersion = buildVersion
        self.executableName = executableName
        self.categoryIdentifier = categoryIdentifier
        self.minimumSystemVersion = minimumSystemVersion
        self.iconFile = iconFile
        self.iconName = iconName
    }
}

/// A file-system fingerprint, not a cryptographic hash. The URL is part of the
/// icon cache key, while these values make same-path icon replacements miss.
struct CatalogIconResourceVersion: Hashable {
    let path: String
    let fileSize: Int64
    let modificationTime: Int64
    let resourceIdentifier: String
    let generationIdentifier: String

    init(
        path: String,
        fileSize: Int64,
        modificationTime: Int64,
        resourceIdentifier: String = "",
        generationIdentifier: String = ""
    ) {
        self.path = path
        self.fileSize = fileSize
        self.modificationTime = modificationTime
        self.resourceIdentifier = resourceIdentifier
        self.generationIdentifier = generationIdentifier
    }
}

struct CatalogIconVersion: Hashable {
    static let empty = CatalogIconVersion(rawValue: "empty")
    let rawValue: String
}

/// Pure and deterministic: input ordering does not affect the version.
enum CatalogVersioning {
    static func iconVersion(
        iconDescriptors: [String],
        resources: [CatalogIconResourceVersion]
    ) -> CatalogIconVersion {
        let descriptorValue = iconDescriptors.sorted().map { token($0) }.joined(separator: "|")
        let resourceValue = resources.sorted {
            if $0.path != $1.path { return $0.path < $1.path }
            if $0.fileSize != $1.fileSize { return $0.fileSize < $1.fileSize }
            if $0.modificationTime != $1.modificationTime { return $0.modificationTime < $1.modificationTime }
            if $0.resourceIdentifier != $1.resourceIdentifier { return $0.resourceIdentifier < $1.resourceIdentifier }
            return $0.generationIdentifier < $1.generationIdentifier
        }.map { resource in
            [
                resource.path,
                String(resource.fileSize),
                String(resource.modificationTime),
                resource.resourceIdentifier,
                resource.generationIdentifier,
            ].map { token($0) }.joined(separator: "|")
        }.joined(separator: "|")
        return CatalogIconVersion(rawValue: ["v1", token(descriptorValue), token(resourceValue)].joined(separator: "|"))
    }

    private static func token(_ value: String) -> String {
        "\(value.utf8.count):\(value)"
    }
}

struct CatalogApplication: Identifiable, Hashable {
    /// Bundle ID, or the resolved bundle path when the bundle has no ID.
    let id: String
    let name: String
    /// Resolved URL used for launching and for badge-free NSWorkspace icons.
    let url: URL
    /// URL at which this copy was discovered, before resolving symlinks.
    let sourceURL: URL
    let category: String?
    let isApple: Bool
    let isUtility: Bool
    let metadata: CatalogBundleMetadata
    let iconVersion: CatalogIconVersion

    var bundleIdentifier: String? { metadata.identifier }

    init(
        id: String? = nil,
        name: String,
        url: URL,
        sourceURL: URL? = nil,
        category: String? = nil,
        isApple: Bool = false,
        isUtility: Bool = false,
        metadata: CatalogBundleMetadata = CatalogBundleMetadata(),
        iconVersion: CatalogIconVersion = .empty
    ) {
        self.id = id ?? metadata.identifier ?? url.path
        self.name = name
        self.url = url
        self.sourceURL = sourceURL ?? url
        self.category = category
        self.isApple = isApple
        self.isUtility = isUtility
        self.metadata = metadata
        self.iconVersion = iconVersion
    }

    /// Adapter for the existing model; AppCatalog and RelaunchModel stay unchanged.
    var appInfo: AppInfo {
        AppInfo(
            id: id,
            name: name,
            url: url,
            category: category,
            isApple: isApple,
            isUtility: isUtility
        )
    }
}

struct CatalogSelectionPolicy {
    let applicationsURL: URL
    let userApplicationsURL: URL
    let systemApplicationsURL: URL

    static var standard: CatalogSelectionPolicy {
        CatalogSelectionPolicy(
            applicationsURL: URL(fileURLWithPath: "/Applications", isDirectory: true),
            userApplicationsURL: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true),
            systemApplicationsURL: URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        )
    }

    /// Lower is preferred. Utilities inherit their containing root's priority.
    func locationRank(for url: URL) -> Int {
        if Self.isURL(url, inside: applicationsURL) { return 0 }
        if Self.isURL(url, inside: userApplicationsURL) { return 1 }
        if Self.isURL(url, inside: systemApplicationsURL) { return 2 }
        return 3
    }

    private static func isURL(_ url: URL, inside root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        var rootPath = root.standardizedFileURL.path
        if rootPath.count > 1 && rootPath.hasSuffix("/") { rootPath.removeLast() }
        return rootPath == "/" ? path.hasPrefix("/") : (path == rootPath || path.hasPrefix(rootPath + "/"))
    }
}

struct CatalogSnapshot {
    let generation: UInt64
    let applications: [CatalogApplication]
    let applicationsByID: [String: CatalogApplication]
    let scannedRoots: [URL]
    let createdAt: Date

    init(generation: UInt64, applications: [CatalogApplication], scannedRoots: [URL], createdAt: Date = Date()) {
        self.generation = generation
        self.applications = applications
        self.applicationsByID = Dictionary(applications.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.scannedRoots = scannedRoots
        self.createdAt = createdAt
    }
}

struct CatalogRootFailure: LocalizedError, Equatable {
    let url: URL
    let message: String

    var errorDescription: String? { "\(url.path): \(message)" }
}

struct CatalogScanFailure: LocalizedError, Equatable {
    let generation: UInt64
    let failures: [CatalogRootFailure]

    var errorDescription: String? {
        failures.map(\.errorDescription).compactMap { $0 }.joined(separator: "\n")
    }
}

/// The scanner distinguishes a successful scan with zero apps from a failure.
enum CatalogScannerResult {
    case success([CatalogApplication])
    case failure([CatalogRootFailure])
}

enum CatalogScanResult {
    case success(CatalogSnapshot)
    case failure(CatalogScanFailure)

    var generation: UInt64 {
        switch self {
        case .success(let snapshot): return snapshot.generation
        case .failure(let failure): return failure.generation
        }
    }
}

enum CatalogRefreshResult {
    case committed(CatalogSnapshot)
    case failed(CatalogScanFailure)
    case superseded(generation: UInt64)

    var generation: UInt64 {
        switch self {
        case .committed(let snapshot): return snapshot.generation
        case .failed(let failure): return failure.generation
        case .superseded(let generation): return generation
        }
    }
}

struct CatalogScanRequest {
    let generation: UInt64
    let roots: [URL]
    let preferredLayoutURLs: [String: URL]
    let selectionPolicy: CatalogSelectionPolicy
    let excludedBundleIdentifier: String?
}

// MARK: - Background catalog service

final class AppCatalogService {
    typealias Scanner = (CatalogScanRequest) -> CatalogScannerResult

    private let roots: [URL]
    private let selectionPolicy: CatalogSelectionPolicy
    private let excludedBundleIdentifier: String?
    private let scanner: Scanner
    private let callbackQueue: DispatchQueue?
    private let scanQueue = DispatchQueue(
        label: "MyRelaunch.AppCatalogService.scan",
        qos: .utility,
        attributes: .concurrent
    )
    /// Serializes snapshot publication and callback enqueueing as well as commit.
    private let commitQueue = DispatchQueue(label: "MyRelaunch.AppCatalogService.commit")

    private let lock = NSLock()
    private var latestGeneration: UInt64 = 0
    private var committedSnapshot: CatalogSnapshot?
    private var layoutURLs: [String: URL]
    private var scanContinuations: [UUID: AsyncStream<CatalogScanResult>.Continuation] = [:]

    init(
        roots: [URL]? = nil,
        selectionPolicy: CatalogSelectionPolicy = .standard,
        layoutURLs: [String: URL] = [:],
        excludedBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        callbackQueue: DispatchQueue? = DispatchQueue.main,
        scanner: Scanner? = nil
    ) {
        self.roots = roots ?? Self.standardRoots()
        self.selectionPolicy = selectionPolicy
        self.layoutURLs = layoutURLs
        self.excludedBundleIdentifier = excludedBundleIdentifier
        self.callbackQueue = callbackQueue
        self.scanner = scanner ?? { CatalogFileScanner.scan($0) }
    }

    static func standardRoots(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
        ]
    }

    var currentSnapshot: CatalogSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return committedSnapshot
    }

    var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return latestGeneration
    }

    func updateLayoutURLs(_ urls: [String: URL]) {
        lock.lock()
        layoutURLs = urls
        lock.unlock()
    }

    /// Starts immediately on a utility queue. A stale completion is reported as
    /// `.superseded`; only the latest successful generation replaces the snapshot.
    @discardableResult
    func refresh(
        layoutURLs updatedLayoutURLs: [String: URL]? = nil,
        completion: ((CatalogRefreshResult) -> Void)? = nil
    ) -> UInt64 {
        lock.lock()
        if let updatedLayoutURLs { layoutURLs = updatedLayoutURLs }
        latestGeneration &+= 1
        let generation = latestGeneration
        let request = CatalogScanRequest(
            generation: generation,
            roots: roots,
            preferredLayoutURLs: layoutURLs,
            selectionPolicy: selectionPolicy,
            excludedBundleIdentifier: excludedBundleIdentifier
        )
        lock.unlock()

        scanQueue.async {
            let scanned = self.scanner(request)
            self.commitQueue.async {
                self.commit(scanned, request: request, completion: completion)
            }
        }
        return generation
    }

    /// Future committed snapshots and latest-generation failures. No disk work is
    /// performed by subscribing and no historical result is replayed.
    func scanEvents() -> AsyncStream<CatalogScanResult> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            scanContinuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.removeScanContinuation(id)
            }
        }
    }

    static func canCommit(generation: UInt64, latestGeneration: UInt64) -> Bool {
        generation == latestGeneration
    }

    /// Pure duplicate selection. A still-present laid-out URL wins first;
    /// otherwise /Applications, user Applications, system, then path order wins.
    static func selectApplications(
        _ candidates: [CatalogApplication],
        layoutURLs: [String: URL] = [:],
        policy: CatalogSelectionPolicy = .standard
    ) -> [CatalogApplication] {
        let grouped = Dictionary(grouping: candidates, by: \.id)
        return grouped.values.compactMap { copies -> CatalogApplication? in
            if let preferred = layoutURLs[copies[0].id] {
                let preferredPath = preferred.standardizedFileURL.path
                let valid = copies.filter {
                    $0.url.standardizedFileURL.path == preferredPath ||
                        $0.sourceURL.standardizedFileURL.path == preferredPath
                }
                if let retained = valid.min(by: { pathOrdered($0, $1) }) {
                    return retained
                }
            }
            return copies.min { lhs, rhs in
                let leftRank = policy.locationRank(for: lhs.sourceURL)
                let rightRank = policy.locationRank(for: rhs.sourceURL)
                if leftRank != rightRank { return leftRank < rightRank }
                return pathOrdered(lhs, rhs)
            }
        }.sorted {
            if $0.id != $1.id { return $0.id < $1.id }
            return pathOrdered($0, $1)
        }
    }

    private static func pathOrdered(
        _ lhs: CatalogApplication,
        _ rhs: CatalogApplication
    ) -> Bool {
        let leftPath = lhs.sourceURL.standardizedFileURL.path
        let rightPath = rhs.sourceURL.standardizedFileURL.path
        if leftPath != rightPath { return leftPath < rightPath }
        let leftResolved = lhs.url.standardizedFileURL.path
        let rightResolved = rhs.url.standardizedFileURL.path
        if leftResolved != rightResolved { return leftResolved < rightResolved }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.iconVersion.rawValue < rhs.iconVersion.rawValue
    }

    private func commit(
        _ scanned: CatalogScannerResult,
        request: CatalogScanRequest,
        completion: ((CatalogRefreshResult) -> Void)?
    ) {
        lock.lock()
        let generation = request.generation
        let isLatest = Self.canCommit(generation: generation, latestGeneration: latestGeneration)
        let refreshResult: CatalogRefreshResult
        var publishedResult: CatalogScanResult?
        var continuations: [AsyncStream<CatalogScanResult>.Continuation] = []

        if isLatest {
            switch scanned {
            case .success(let applications):
                let snapshot = CatalogSnapshot(
                    generation: generation,
                    applications: applications,
                    scannedRoots: request.roots
                )
                committedSnapshot = snapshot
                refreshResult = .committed(snapshot)
                publishedResult = .success(snapshot)
            case .failure(let failures):
                let failure = CatalogScanFailure(generation: generation, failures: failures)
                // Deliberately retain the last good snapshot.
                refreshResult = .failed(failure)
                publishedResult = .failure(failure)
            }
            continuations = Array(scanContinuations.values)
        } else {
            refreshResult = .superseded(generation: generation)
        }
        lock.unlock()

        // commitQueue keeps AsyncStream values and main-queue callback order in
        // exactly the same order as their successful generation checks.
        if let publishedResult {
            for continuation in continuations { continuation.yield(publishedResult) }
        }
        if let completion {
            deliver { completion(refreshResult) }
        }
    }

    private func removeScanContinuation(_ id: UUID) {
        lock.lock()
        scanContinuations.removeValue(forKey: id)
        lock.unlock()
    }

    private func deliver(_ callback: @escaping () -> Void) {
        guard let callbackQueue else {
            callback()
            return
        }
        callbackQueue.async(execute: callback)
    }

    deinit {
        for continuation in scanContinuations.values { continuation.finish() }
    }
}

// MARK: - File-system scanner

/// Synchronous implementation called only by AppCatalogService's utility queue.
/// Missing directories are a valid empty result (notably ~/Applications); other
/// enumeration errors fail the whole generation instead of publishing a partial scan.
enum CatalogFileScanner {
    static func scan(_ request: CatalogScanRequest) -> CatalogScannerResult {
        let fileManager = FileManager.default
        var failures: [CatalogRootFailure] = []
        var candidates: [CatalogApplication] = []
        var visitedDirectories = Set<String>()
        var seenSourcePaths = Set<String>()

        for root in request.roots {
            collect(
                root,
                depth: 2,
                request: request,
                fileManager: fileManager,
                failures: &failures,
                candidates: &candidates,
                visitedDirectories: &visitedDirectories,
                seenSourcePaths: &seenSourcePaths
            )
        }

        guard failures.isEmpty else { return .failure(failures) }
        return .success(AppCatalogService.selectApplications(
            candidates,
            layoutURLs: request.preferredLayoutURLs,
            policy: request.selectionPolicy
        ))
    }

    private static func collect(
        _ directory: URL,
        depth: Int,
        request: CatalogScanRequest,
        fileManager: FileManager,
        failures: inout [CatalogRootFailure],
        candidates: inout [CatalogApplication],
        visitedDirectories: inout Set<String>,
        seenSourcePaths: inout Set<String>
    ) {
        let canonicalDirectory = directory.resolvingSymlinksInPath().standardizedFileURL.path
        guard visitedDirectories.insert(canonicalDirectory).inserted else { return }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        do {
            // Do not use .skipsHiddenFiles: valid app symlinks can carry that flag.
            let items = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys
            ).sorted { $0.path < $1.path }

            for url in items where !url.lastPathComponent.hasPrefix(".") {
                if url.pathExtension.lowercased() == "app" {
                    let sourcePath = url.standardizedFileURL.path
                    guard seenSourcePaths.insert(sourcePath).inserted else { continue }
                    if let app = makeApplication(
                        at: url,
                        request: request,
                        fileManager: fileManager
                    ) {
                        candidates.append(app)
                    }
                } else if depth > 0 {
                    do {
                        let values = try url.resourceValues(forKeys: Set(keys))
                        if values.isDirectory == true && values.isPackage != true {
                            collect(
                                url,
                                depth: depth - 1,
                                request: request,
                                fileManager: fileManager,
                                failures: &failures,
                                candidates: &candidates,
                                visitedDirectories: &visitedDirectories,
                                seenSourcePaths: &seenSourcePaths
                            )
                        }
                    } catch where isMissing(error) {
                        continue // A directory removed during this scan is already absent.
                    } catch {
                        failures.append(CatalogRootFailure(url: url, message: error.localizedDescription))
                    }
                }
            }
        } catch where isMissing(error) {
            return
        } catch {
            failures.append(CatalogRootFailure(url: directory, message: error.localizedDescription))
        }
    }

    private static func makeApplication(
        at sourceURL: URL,
        request: CatalogScanRequest,
        fileManager: FileManager
    ) -> CatalogApplication? {
        let resolvedURL = sourceURL.resolvingSymlinksInPath()
        let bundle = Bundle(url: resolvedURL) ?? Bundle(url: sourceURL)
        let info = bundle?.infoDictionary ?? propertyList(at: resolvedURL.appendingPathComponent("Contents/Info.plist"))
        let localized = bundle?.localizedInfoDictionary ?? [:]

        if (info["LSBackgroundOnly"] as? Bool) == true { return nil }
        let bundleID = string("CFBundleIdentifier", in: info)
        if let excluded = request.excludedBundleIdentifier, bundleID == excluded { return nil }

        let displayName = string("CFBundleDisplayName", in: localized)
            ?? string("CFBundleDisplayName", in: info)
        let bundleName = string("CFBundleName", in: localized)
            ?? string("CFBundleName", in: info)
        var fileSystemName = fileManager.displayName(atPath: sourceURL.path)
        if fileSystemName.lowercased().hasSuffix(".app") { fileSystemName.removeLast(4) }
        let name = displayName ?? bundleName ?? fileSystemName
        guard !name.isEmpty else { return nil }

        let categoryID = string("LSApplicationCategoryType", in: info)
        let metadata = CatalogBundleMetadata(
            identifier: bundleID,
            displayName: displayName,
            bundleName: bundleName,
            shortVersionString: string("CFBundleShortVersionString", in: info),
            buildVersion: string("CFBundleVersion", in: info),
            executableName: string("CFBundleExecutable", in: info),
            categoryIdentifier: categoryID,
            minimumSystemVersion: string("LSMinimumSystemVersion", in: info),
            iconFile: string("CFBundleIconFile", in: info),
            iconName: string("CFBundleIconName", in: info)
        )
        let sourceParent = sourceURL.deletingLastPathComponent().lastPathComponent
        let resolvedParent = resolvedURL.deletingLastPathComponent().lastPathComponent

        return CatalogApplication(
            id: bundleID ?? resolvedURL.path,
            name: name,
            url: resolvedURL,
            sourceURL: sourceURL.standardizedFileURL,
            category: categoryID.flatMap(AppCatalog.categoryName),
            isApple: bundleID?.hasPrefix("com.apple.") == true,
            isUtility: sourceParent == "Utilities" || resolvedParent == "Utilities",
            metadata: metadata,
            iconVersion: makeIconVersion(bundleURL: resolvedURL, info: info)
        )
    }

    private static func makeIconVersion(bundleURL: URL, info: [String: Any]) -> CatalogIconVersion {
        let resourcesDirectory = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        var descriptors: [String] = []
        var resourceURLs = [bundleURL.appendingPathComponent("Contents/Info.plist")]

        func addDescriptor(_ key: String, _ value: String) {
            descriptors.append("\(key)=\(value)")
        }
        func addIconResource(named name: String) {
            resourceURLs.append(resourcesDirectory.appendingPathComponent(name))
            if URL(fileURLWithPath: name).pathExtension.isEmpty {
                resourceURLs.append(resourcesDirectory.appendingPathComponent(name + ".icns"))
            }
        }

        if let iconFile = string("CFBundleIconFile", in: info) {
            addDescriptor("CFBundleIconFile", iconFile)
            addIconResource(named: iconFile)
        }
        if let iconName = string("CFBundleIconName", in: info) {
            addDescriptor("CFBundleIconName", iconName)
            addIconResource(named: iconName)
        }
        if let iconFiles = info["CFBundleIconFiles"] as? [String] {
            for name in iconFiles.sorted() {
                addDescriptor("CFBundleIconFiles", name)
                addIconResource(named: name)
            }
        }
        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
            if let iconName = string("CFBundleIconName", in: primary) {
                addDescriptor("CFBundleIcons.CFBundleIconName", iconName)
                addIconResource(named: iconName)
            }
            if let iconFiles = primary["CFBundleIconFiles"] as? [String] {
                for name in iconFiles.sorted() {
                    addDescriptor("CFBundleIcons.CFBundleIconFiles", name)
                    addIconResource(named: name)
                }
            }
        }

        // Modern asset-catalog icons and Finder's custom bundle icon.
        resourceURLs.append(resourcesDirectory.appendingPathComponent("Assets.car"))
        resourceURLs.append(bundleURL.appendingPathComponent("Icon\r"))
        if descriptors.isEmpty {
            resourceURLs.append(resourcesDirectory.appendingPathComponent("AppIcon.icns"))
            resourceURLs.append(resourcesDirectory.appendingPathComponent("icon.icns"))
        }

        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey,
            .generationIdentifierKey,
        ]
        var seenPaths = Set<String>()
        let versions = resourceURLs.compactMap { url -> CatalogIconResourceVersion? in
            guard seenPaths.insert(url.standardizedFileURL.path).inserted,
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile != false else { return nil }
            let date = values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
            let resourceID = values.fileResourceIdentifier.map { String(describing: $0) } ?? ""
            let generationID = values.generationIdentifier.map { String(describing: $0) } ?? ""
            return CatalogIconResourceVersion(
                path: relativePath(of: url, to: bundleURL),
                fileSize: Int64(values.fileSize ?? 0),
                modificationTime: Int64((date * 1_000_000_000).rounded()),
                resourceIdentifier: resourceID,
                generationIdentifier: generationID
            )
        }
        return CatalogVersioning.iconVersion(iconDescriptors: descriptors, resources: versions)
    }

    private static func propertyList(at url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return [:] }
        return dictionary
    }

    private static func string(_ key: String, in dictionary: [String: Any]) -> String? {
        guard let value = dictionary[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func relativePath(of url: URL, to bundleURL: URL) -> String {
        let path = url.standardizedFileURL.path
        var root = bundleURL.standardizedFileURL.path
        if !root.hasSuffix("/") { root += "/" }
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    private static func isMissing(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSCocoaErrorDomain else { return false }
        return nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError
    }
}

// MARK: - Immutable icon values

struct CatalogIconKey: Hashable {
    let applicationID: String
    let url: URL
    let version: CatalogIconVersion

    init(application: CatalogApplication) {
        applicationID = application.id
        url = application.url
        version = application.iconVersion
    }

    fileprivate var cacheKey: NSString {
        let values = [
            applicationID,
            url.standardizedFileURL.path,
            version.rawValue,
        ]
        return values.map { "\($0.utf8.count):\($0)" }.joined(separator: "|") as NSString
    }
}

struct CatalogIcon {
    let key: CatalogIconKey
    let image: NSImage
    let pixelSize: Int
    let cost: Int
}

struct CatalogIconError: LocalizedError {
    enum Reason {
        case iconUnavailable
        case bitmapUnavailable
        case renderingFailed
    }

    let key: CatalogIconKey
    let reason: Reason

    var errorDescription: String? {
        let detail: String
        switch reason {
        case .iconUnavailable: detail = "NSWorkspace returned no icon"
        case .bitmapUnavailable: detail = "The icon has no CGImage representation"
        case .renderingFailed: detail = "The 256px bitmap could not be created"
        }
        return "\(key.url.path): \(detail)"
    }
}

enum CatalogIconEvent {
    case loaded(CatalogIcon, cacheHit: Bool)
    case failed(CatalogIconError)
}

enum CatalogIconPriority: Equatable {
    case visible
    case prefetch
    case normal
    case background

    fileprivate var rank: Int {
        switch self {
        case .background: return 0
        case .normal: return 1
        case .prefetch: return 2
        case .visible: return 3
        }
    }

    fileprivate var operationPriority: Operation.QueuePriority {
        switch self {
        case .visible: return .veryHigh
        case .prefetch: return .high
        case .normal: return .normal
        case .background: return .low
        }
    }
}

private final class CachedCatalogIcon: NSObject {
    let icon: CatalogIcon

    init(_ icon: CatalogIcon) {
        self.icon = icon
    }
}

// MARK: - Background, bounded icon service

final class CatalogIconService {
    typealias Completion = (Result<CatalogIcon, CatalogIconError>) -> Void

    static let defaultTotalCostLimit = 64 * 1024 * 1024

    private struct InFlight {
        let operation: BlockOperation
        var basePriority: CatalogIconPriority
        var callbacks: [Completion]
    }

    private let pixelSize: Int
    private let callbackQueue: DispatchQueue?
    private let iconProvider: (URL) -> NSImage?
    private let cache = NSCache<NSString, CachedCatalogIcon>()
    private let operationQueue = OperationQueue()
    private let lock = NSLock()
    private var inFlight: [CatalogIconKey: InFlight] = [:]
    private var latestKeyByID: [String: CatalogIconKey] = [:]
    private var cachedKeyByID: [String: CatalogIconKey] = [:]
    private var visibleIDs = Set<String>()
    private var iconContinuations: [UUID: AsyncStream<CatalogIconEvent>.Continuation] = [:]

    init(
        pixelSize: Int = 256,
        maximumConcurrentLoads: Int = 4,
        totalCostLimit: Int = CatalogIconService.defaultTotalCostLimit,
        callbackQueue: DispatchQueue? = DispatchQueue.main,
        iconProvider: ((URL) -> NSImage?)? = nil
    ) {
        self.pixelSize = max(1, pixelSize)
        self.callbackQueue = callbackQueue
        self.iconProvider = iconProvider ?? { NSWorkspace.shared.icon(forFile: $0.path) }
        operationQueue.name = "MyRelaunch.CatalogIconService"
        operationQueue.qualityOfService = .userInitiated
        operationQueue.maxConcurrentOperationCount = max(1, maximumConcurrentLoads)
        cache.totalCostLimit = max(0, totalCostLimit)
    }

    var totalCostLimit: Int { cache.totalCostLimit }
    var maximumConcurrentLoads: Int { operationQueue.maxConcurrentOperationCount }

    /// Cache lookup only: unlike the old IconCache, a miss never calls NSWorkspace.
    func cachedIcon(for application: CatalogApplication) -> CatalogIcon? {
        cache.object(forKey: CatalogIconKey(application: application).cacheKey)?.icon
    }

    func cachedImage(for application: CatalogApplication) -> NSImage? {
        cachedIcon(for: application)?.image
    }

    @discardableResult
    func requestIcon(
        for application: CatalogApplication,
        priority: CatalogIconPriority = .normal,
        completion: Completion? = nil
    ) -> CatalogIconKey {
        let key = CatalogIconKey(application: application)
        var cached: CatalogIcon?
        var oldCachedKey: CatalogIconKey?
        var operationToStart: BlockOperation?

        lock.lock()
        latestKeyByID[application.id] = key
        let effectivePriority = visibleIDs.contains(application.id) ? .visible : priority

        if let hit = cache.object(forKey: key.cacheKey)?.icon {
            cached = hit
            oldCachedKey = cachedKeyByID.updateValue(key, forKey: application.id)
        } else if var existing = inFlight[key] {
            if priority.rank > existing.basePriority.rank {
                existing.basePriority = priority
            }
            let boosted: CatalogIconPriority = visibleIDs.contains(application.id) ? .visible : existing.basePriority
            existing.operation.queuePriority = boosted.operationPriority
            if let completion { existing.callbacks.append(completion) }
            inFlight[key] = existing
        } else {
            let operation = BlockOperation()
            operation.queuePriority = effectivePriority.operationPriority
            operation.addExecutionBlock { [weak self] in
                guard let self else { return }
                let result = autoreleasepool { self.renderIcon(for: key) }
                self.finish(key: key, result: result)
            }
            var callbacks: [Completion] = []
            if let completion { callbacks.append(completion) }
            inFlight[key] = InFlight(
                operation: operation,
                basePriority: priority,
                callbacks: callbacks
            )
            operationToStart = operation
        }
        lock.unlock()

        if let oldCachedKey, oldCachedKey != key {
            cache.removeObject(forKey: oldCachedKey.cacheKey)
        }
        if let cached {
            publish(.loaded(cached, cacheHit: true))
            if let completion { deliver { completion(.success(cached)) } }
        }
        if let operationToStart { operationQueue.addOperation(operationToStart) }
        return key
    }

    /// Visible IDs are queued ahead of adjacent-page prefetch and background work.
    func requestIcons(
        for applications: [CatalogApplication],
        visibleIDs: Set<String>,
        backgroundPriority: CatalogIconPriority = .background,
        completion: Completion? = nil
    ) {
        updateVisibleIDs(visibleIDs)
        // Enqueue visible work first as well as setting queuePriority, so a busy
        // queue cannot consume all worker slots with the tail of a large page list.
        let ordered = applications.filter { visibleIDs.contains($0.id) }
            + applications.filter { !visibleIDs.contains($0.id) }
        for application in ordered {
            requestIcon(
                for: application,
                priority: visibleIDs.contains(application.id) ? .visible : backgroundPriority,
                completion: completion
            )
        }
    }

    /// Re-prioritizes queued operations without restarting work already rendering.
    func updateVisibleIDs(_ ids: Set<String>) {
        lock.lock()
        visibleIDs = ids
        let entries = inFlight
        for (key, var entry) in entries {
            if entry.basePriority == .visible { entry.basePriority = .normal }
            let priority: CatalogIconPriority = ids.contains(key.applicationID) ? .visible : entry.basePriority
            entry.operation.queuePriority = priority.operationPriority
            inFlight[key] = entry
        }
        lock.unlock()
    }

    func iconEvents() -> AsyncStream<CatalogIconEvent> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock()
            iconContinuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.removeIconContinuation(id)
            }
        }
    }

    func removeCachedIcon(forApplicationID id: String) {
        lock.lock()
        let key = cachedKeyByID.removeValue(forKey: id)
        lock.unlock()
        if let key { cache.removeObject(forKey: key.cacheKey) }
    }

    func removeAllCachedIcons() {
        lock.lock()
        cachedKeyByID.removeAll()
        lock.unlock()
        cache.removeAllObjects()
    }

    private func renderIcon(for key: CatalogIconKey) -> Result<CatalogIcon, CatalogIconError> {
        guard let source = iconProvider(key.url) else {
            return .failure(CatalogIconError(key: key, reason: .iconUnavailable))
        }
        let side = CGFloat(pixelSize)
        var proposedRect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let sourceImage = source.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            return .failure(CatalogIconError(key: key, reason: .bitmapUnavailable))
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: pixelSize * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return .failure(CatalogIconError(key: key, reason: .renderingFailed))
        }

        context.interpolationQuality = .high
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(sourceImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let rendered = context.makeImage() else {
            return .failure(CatalogIconError(key: key, reason: .renderingFailed))
        }

        let bitmap = NSBitmapImageRep(cgImage: rendered)
        let image = NSImage(size: NSSize(width: side / 2, height: side / 2))
        image.addRepresentation(bitmap)
        image.size = NSSize(width: side / 2, height: side / 2)
        let icon = CatalogIcon(
            key: key,
            image: image,
            pixelSize: pixelSize,
            cost: bitmap.bytesPerRow * bitmap.pixelsHigh
        )
        return .success(icon)
    }

    private func finish(key: CatalogIconKey, result: Result<CatalogIcon, CatalogIconError>) {
        if case .success(let icon) = result {
            cache.setObject(CachedCatalogIcon(icon), forKey: key.cacheKey, cost: icon.cost)
        }

        lock.lock()
        let completed = inFlight.removeValue(forKey: key)
        var oldCachedKey: CatalogIconKey?
        if case .success = result, latestKeyByID[key.applicationID] == key {
            oldCachedKey = cachedKeyByID.updateValue(key, forKey: key.applicationID)
        }
        lock.unlock()

        if let oldCachedKey, oldCachedKey != key {
            cache.removeObject(forKey: oldCachedKey.cacheKey)
        }

        switch result {
        case .success(let icon): publish(.loaded(icon, cacheHit: false))
        case .failure(let error): publish(.failed(error))
        }
        for callback in completed?.callbacks ?? [] {
            deliver { callback(result) }
        }
    }

    private func publish(_ event: CatalogIconEvent) {
        lock.lock()
        let continuations = Array(iconContinuations.values)
        lock.unlock()
        for continuation in continuations { continuation.yield(event) }
    }

    private func removeIconContinuation(_ id: UUID) {
        lock.lock()
        iconContinuations.removeValue(forKey: id)
        lock.unlock()
    }

    private func deliver(_ callback: @escaping () -> Void) {
        guard let callbackQueue else {
            callback()
            return
        }
        callbackQueue.async(execute: callback)
    }

    deinit {
        operationQueue.cancelAllOperations()
        for continuation in iconContinuations.values { continuation.finish() }
    }
}

