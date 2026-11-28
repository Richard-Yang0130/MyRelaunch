import AppKit
import Observation
import QuartzCore
import SwiftUI

/// All launcher-owned interface copy comes from the String Catalog. Values read
/// from application bundles (including names and categories) remain untouched.
enum L10n {
    static var resourceBundle: Bundle { .module }

    static func text(_ key: String) -> String {
        resourceBundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: arguments)
    }

    static func page(_ page: Int, count: Int) -> String {
        format("page.status", page, count)
    }

    static func applications(_ count: Int) -> String {
        format(count == 1 ? "folder.applications.one" : "folder.applications.other", count)
    }

    static func searchResults(_ count: Int) -> String {
        format(count == 1 ? "search.result.one" : "search.result.other", count)
    }
}

enum LauncherFocusTarget: Equatable {
    case search
    case folderName
    case entry(String)
    case searchResult(String)
    case pageDots
}

struct LauncherFocusRequest: Equatable {
    let target: LauncherFocusTarget
    let token: UInt64
}

enum Origin: Equatable {
    case main
    case folder(UUID)
    case search
}

enum PagerContext: Equatable { case main, search, folder }

struct Slot: Equatable {
    var page: Int
    var index: Int
}

/// Logical page plus one continuously animated position in page units. Finger
/// tracking and settling both write `position`; views never derive translation
/// independently from `page` or a second pixel offset.
@Observable
@MainActor
final class Pager {
    var page = 0
    var position: CGFloat = 0

    @ObservationIgnored private let automaticallyAdvances: Bool
    @ObservationIgnored private var velocity: CGFloat = 0
    @ObservationIgnored private var spring: PagerSpring?
    @ObservationIgnored private var positionTask: Task<Void, Never>?

    init(automaticallyAdvances: Bool = true) {
        self.automaticallyAdvances = automaticallyAdvances
    }

    /// Interrupts a settle at its actual fractional position, not at `page`.
    func beginTracking() {
        positionTask?.cancel()
        positionTask = nil
        spring = nil
        velocity = 0
    }

    func trackPosition(_ newPosition: CGFloat) {
        beginTracking()
        position = newPosition
    }

    func reset(to target: Int) {
        beginTracking()
        page = target
        position = CGFloat(target)
    }

    /// Updates logical state immediately, then converges from the current value.
    /// Tests can disable automatic advancement and supply exact time steps.
    func settle(to target: Int, animated: Bool) {
        let destination = CGFloat(target)
        let initialVelocity = velocity
        positionTask?.cancel()
        positionTask = nil
        spring = nil
        page = target

        guard animated, position != destination || abs(initialVelocity) > 0.000_001 else {
            position = destination
            velocity = 0
            return
        }
        spring = PagerSpring(origin: position, initialVelocity: initialVelocity, target: destination)
        if automaticallyAdvances { startPositionTask() }
    }

    /// Single deterministic spring step, also used by the display-frequency task.
    func advanceAnimation(by delta: TimeInterval) {
        guard var spring else { return }
        let sample = spring.advance(by: delta)
        position = sample.position
        velocity = sample.velocity
        if sample.finished {
            position = spring.target
            velocity = 0
            self.spring = nil
            positionTask?.cancel()
            positionTask = nil
        } else {
            self.spring = spring
        }
    }

    private func startPositionTask() {
        positionTask = Task { @MainActor [weak self] in
            var previous = CACurrentMediaTime()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: 8_000_000)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, self.spring != nil else { return }
                let now = CACurrentMediaTime()
                self.advanceAnimation(by: now - previous)
                previous = now
                if self.spring == nil { return }
            }
        }
    }

    static func draggedPosition(
        start: CGFloat,
        translation: CGFloat,
        width: CGFloat,
        pageCount: Int
    ) -> CGFloat {
        guard width > 0, pageCount > 0 else { return start }
        let proposed = start - translation / width
        let last = CGFloat(pageCount - 1)
        if proposed < 0 { return rubberBand(proposed, dimension: 1) }
        if proposed > last { return last + rubberBand(proposed - last, dimension: 1) }
        return proposed
    }

    static func targetPage(
        start: CGFloat,
        current: CGFloat,
        translation: CGFloat,
        width: CGFloat,
        velocity: CGFloat,
        pageCount: Int
    ) -> Int {
        guard pageCount > 0 else { return 0 }
        let anchor = Int(start.rounded())
        var target: Int
        if abs(velocity) > 450 {
            target = anchor + (velocity < 0 ? 1 : -1)
        } else if width > 0, abs(translation) > width * 0.15 {
            target = anchor + (translation < 0 ? 1 : -1)
        } else {
            target = Int(current.rounded())
        }
        return min(max(0, target), pageCount - 1)
    }

    private static func rubberBand(_ value: CGFloat, dimension: CGFloat) -> CGFloat {
        let c: CGFloat = 0.55
        let result = (1 - 1 / (abs(value) * c / dimension + 1)) * dimension
        return value < 0 ? -result : result
    }
}

/// Analytic under-damped spring matching the former response/damping pair. An
/// absolute-time sample avoids cumulative integration drift and makes reversing
/// from a fractional position deterministic.
private struct PagerSpring {
    private static let response = 0.38
    private static let dampingFraction = 0.9

    let target: CGFloat
    private let displacement: Double
    private let initialVelocity: Double
    private var elapsed: Double = 0

    init(origin: CGFloat, initialVelocity: CGFloat, target: CGFloat) {
        displacement = Double(origin - target)
        self.initialVelocity = Double(initialVelocity)
        self.target = target
    }

    mutating func advance(by delta: TimeInterval) -> (position: CGFloat, velocity: CGFloat, finished: Bool) {
        elapsed += max(0, delta)
        let omega = 2 * Double.pi / Self.response
        let decay = Self.dampingFraction * omega
        let dampedOmega = omega * sqrt(1 - Self.dampingFraction * Self.dampingFraction)
        let exponential = exp(-decay * elapsed)
        let sine = sin(dampedOmega * elapsed)
        let cosine = cos(dampedOmega * elapsed)
        let coefficient = (initialVelocity + decay * displacement) / dampedOmega
        let value = exponential * (displacement * cosine + coefficient * sine)
        let speed = exponential * (
            (coefficient * dampedOmega - decay * displacement) * cosine
                - (displacement * dampedOmega + decay * coefficient) * sine
        )
        let position = Double(target) + value
        let finished = abs(value) < 0.000_1 && abs(speed) < 0.001
        return (CGFloat(position), CGFloat(speed), finished)
    }
}

struct DragState {
    var entry: Entry
    var origin: Origin
    var mode: Origin
    /// Cursor minus the dragged icon's center at pickup.
    var grab: CGSize
    /// Main pages with the dragged entry removed.
    var basePages: [[Entry]]
    /// Where the placeholder sits in `basePages`, if anywhere.
    var insert: Slot?
    var folderBase: [String] = []
    var folderInsert = 0
    /// The folder page at pickup, restored when an internal drag is canceled.
    var originFolderPage: Int?
    var mergeTarget: String?
    var landing = false
    var landingScale: CGFloat = 1
}

private enum Candidate: Equatable {
    case none
    case reflow(Slot)
    case merge(String)
    case folder(Int)

    var isMerge: Bool { if case .merge = self { return true }; return false }
}

private struct ScrollTracker {
    var context: PagerContext?
    var startPosition: CGFloat = 0
    var raw: CGFloat = 0
    var velocity: CGFloat = 0
    var lastTime: TimeInterval = 0
    var lastWheel: TimeInterval = 0
}

@MainActor
protocol AppLaunching {
    func launch(_ app: AppInfo, completion: @escaping (Result<Void, Error>) -> Void)
}

@MainActor
struct WorkspaceApplicationLauncher: AppLaunching {
    func launch(_ app: AppInfo, completion: @escaping (Result<Void, Error>) -> Void) {
        NSWorkspace.shared.openApplication(
            at: app.url,
            configuration: NSWorkspace.OpenConfiguration()
        ) { runningApplication, error in
            if let error {
                completion(.failure(error))
            } else if runningApplication != nil {
                completion(.success(()))
            } else {
                completion(.failure(NSError(
                    domain: "com.myrelaunch.launchpad.launch",
                    code: 1,
                     userInfo: [NSLocalizedDescriptionKey: L10n.text("error.systemNoRunningApplication")]
                )))
            }
        }
    }
}

@Observable
@MainActor
final class RelaunchModel {
    struct AlertContent: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let retryApplication: AppInfo?
    }

    private enum LayoutOrigin {
        case empty
        case repository
        case legacyRepository
        case launchpad
        case failed
    }

    private struct PendingCatalog {
        let snapshot: CatalogSnapshot
        let generation: Generation
    }

    private struct LaunchRequest: Equatable {
        let token: UInt64
        let opening: Generation
    }

    private struct PendingSave: Sendable {
        let pages: [[Entry]]
        let preferredURLs: [String: URL]
        let recovery: LayoutRecovery
    }

    private let session: LaunchpadState<[[Entry]]>
    var catalog: [String: AppInfo] = [:]
    var cols = 6
    var rows = 3
    var size = CGSize(width: 1440, height: 900)
    var topInset: CGFloat = 0

    let main = Pager()
    let search = Pager()
    let folderPager = Pager()

    var pages: [[Entry]] {
        get { session.stableLayout }
        set { session.setStableLayout(newValue) }
    }
    var query: String { session.query }
    private var gridSelection: Int?
    private var folderGridSelection: Int?
    var selection: Int? {
        get {
            if openFolderID != nil { return folderGridSelection }
            return isSearching ? session.searchSelection : gridSelection
        }
        set {
            if openFolderID != nil { folderGridSelection = newValue }
            else if isSearching { session.setSearchSelection(newValue) }
            else { gridSelection = newValue }
        }
    }
    var openFolderID: UUID? { session.openFolderID }
    private(set) var results: [AppInfo] = []
    var drag: DragState?
    /// Kept apart from `drag` so cursor motion only redraws the floating icon.
    var dragLocation: CGPoint = .zero
    var appearance = 0.0
    var optionHeld = false {
        didSet { session.setOrganizing(optionHeld) }
    }
    var focusToken = 0
    private(set) var focusRequest: LauncherFocusRequest?
    @ObservationIgnored private var focusSequence: UInt64 = 0
    @ObservationIgnored private(set) var keyboardFocus: LauncherFocusTarget?
    @ObservationIgnored var accessibilityReduceMotion = false
    @ObservationIgnored private(set) var lastAccessibilityAnnouncement: String?
    var wallpaper: NSImage?
    private(set) var wallpaperLuminance: Double?
    var isHiding: Bool { session.visibility == .dismissing }
    var visibility: LauncherVisibility { session.visibility }
    /// Initial persistence and catalog work have committed, and no visibility
    /// animation is in flight. Used only by the opt-in performance benchmark.
    var isStableForBenchmark: Bool {
        didBootstrap && !isLoadingInitialLayout && hasCommittedCatalog
            && (visibility == .visible || visibility == .hidden)
    }
    var benchmarkState: String {
        "bootstrap=\(didBootstrap) loading=\(isLoadingInitialLayout) catalog=\(hasCommittedCatalog) visibility=\(visibility)"
    }
    private(set) var alert: AlertContent?
    private var visibleIconImages: [String: NSImage] = [:]

    @ObservationIgnored var onHide: (() -> Void)?
    @ObservationIgnored private let repository: LayoutRepository
    @ObservationIgnored private let catalogService: AppCatalogService
    @ObservationIgnored private let iconService: CatalogIconService
    @ObservationIgnored private let launcher: AppLaunching
    @ObservationIgnored private let performanceProbe: PerformanceProbe
    @ObservationIgnored private lazy var wallpaperCoordinator = DesktopWallpaperCoordinator(
        onGenerationChange: { [weak self] result, generation in
            self?.publishWallpaper(result, generation: generation)
        }
    )
    @ObservationIgnored private var catalogApplications: [String: CatalogApplication] = [:]
    @ObservationIgnored private(set) var preferredURLs: [String: URL] = [:]
    @ObservationIgnored private(set) var layoutRecovery = LayoutRecovery()
    @ObservationIgnored private var searchIndex = Search.Index([])
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var saveSequence: UInt64 = 0
    @ObservationIgnored private var launchSequence: UInt64 = 0
    @ObservationIgnored private var latestLaunchRequest: LaunchRequest?
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private var acceptsLayoutUpdates = true
    @ObservationIgnored private var didBootstrap = false
    @ObservationIgnored private var isLoadingInitialLayout = false
    @ObservationIgnored private var layoutOrigin: LayoutOrigin = .empty
    @ObservationIgnored private var hasCommittedCatalog = false
    @ObservationIgnored private var isRefreshingCatalog = false
    @ObservationIgnored private var lastCatalogRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var pendingCatalog: PendingCatalog?
    @ObservationIgnored private var activeWallpaperGeneration: Generation?
    @ObservationIgnored private var dragGeneration: Generation?
    @ObservationIgnored private var currentVisibleIconIDs = Set<String>()
    @ObservationIgnored private var transientVisibleIconIDs = Set<String>()
    @ObservationIgnored private var pending: Candidate = .none
    @ObservationIgnored private var pendingWork: DispatchWorkItem?
    @ObservationIgnored private var pendingAnchor: CGPoint = .zero
    @ObservationIgnored private var edgeWork: DispatchWorkItem?
    @ObservationIgnored private var edgeDir = 0
    @ObservationIgnored private var dragMonitor: Any?
    @ObservationIgnored private var scroll = ScrollTracker()

    private let reflowSpring = Animation.spring(response: 0.32, dampingFraction: 0.86)

    init(
        repository: LayoutRepository = LayoutRepository(),
        catalogService: AppCatalogService = AppCatalogService(),
        iconService: CatalogIconService = CatalogIconService(),
        launcher: AppLaunching? = nil,
        performanceProbe: PerformanceProbe? = nil
    ) {
        self.repository = repository
        self.catalogService = catalogService
        self.iconService = iconService
        self.launcher = launcher ?? WorkspaceApplicationLauncher()
        self.performanceProbe = performanceProbe ?? .shared
        self.session = LaunchpadState(stableLayout: [[]])
    }

    // MARK: Derived state

    var metrics: GridMetrics { GridMetrics(size: size, cols: cols, rows: rows, topInset: topInset) }
    var capacity: Int { cols * rows }
    var isSearching: Bool { !query.isEmpty }
    var isEditing: Bool { drag != nil || optionHeld }

    /// Pages as currently shown, including the drag placeholder.
    var displayPages: [[Entry]] {
        guard let d = drag, !d.landing, d.mode == .main else { return pages }
        return mainPages(inserting: d)
    }

    private func mainPages(inserting d: DragState) -> [[Entry]] {
        var p = d.basePages
        if let s = d.insert {
            while p.count <= s.page { p.append([]) }
            p[s.page].insert(d.entry, at: min(s.index, p[s.page].count))
        }
        return Layout.normalize(p, capacity: capacity, removeEmpty: false)
    }

    var mainPageCount: Int {
        let n = displayPages.count
        // While dragging, offer one empty page past the end, like Launchpad.
        if let d = drag, !d.landing, d.mode == .main { return n + 1 }
        return n
    }

    var openFolder: Folder? {
        guard let id = openFolderID else { return nil }
        return Layout.folder(id, in: pages)
    }

    func folderApps(_ f: Folder) -> [String] {
        guard let d = drag, !d.landing, d.mode == .folder(f.id), case .app(let a) = d.entry else { return f.apps }
        var apps = d.folderBase
        apps.insert(a, at: min(d.folderInsert, apps.count))
        return apps
    }

    func folderMetrics(_ count: Int) -> FolderMetrics { FolderMetrics(grid: metrics, count: count) }

    func accessibilityValue(for entry: Entry, origin: Origin) -> String {
        let position: String
        switch origin {
        case .main:
            if let location = Layout.locate(entry.id, in: displayPages),
               displayPages.indices.contains(location.page) {
                position = L10n.format(
                    "accessibility.gridPosition",
                    location.page + 1,
                    location.index + 1,
                    displayPages[location.page].count
                )
            } else {
                position = ""
            }
        case .folder(let id):
            if case .app(let appID) = entry,
               let folder = Layout.folder(id, in: pages),
               let index = folder.apps.firstIndex(of: appID) {
                position = L10n.format("accessibility.itemPosition", index + 1, folder.apps.count)
            } else {
                position = ""
            }
        case .search:
            position = ""
        }

        let detail: String
        switch entry {
        case .app(let id): detail = catalog[id]?.category ?? L10n.text("application.fallback")
        case .folder(let folder): detail = L10n.applications(folder.apps.count)
        }
        guard !position.isEmpty else { return detail }
        return L10n.format("accessibility.valueSeparator", detail, position)
    }

    func keyboardFocusDidChange(_ target: LauncherFocusTarget, focused: Bool) {
        if focused { keyboardFocus = target }
        else if keyboardFocus == target { keyboardFocus = nil }
    }

    func selectForKeyboardFocus(_ entry: Entry, origin: Origin) {
        switch origin {
        case .main:
            guard displayPages.indices.contains(main.page),
                  let index = displayPages[main.page].firstIndex(where: { $0.id == entry.id }) else { return }
            gridSelection = index
        case .folder(let id):
            guard case .app(let appID) = entry, let folder = Layout.folder(id, in: pages) else { return }
            let apps = folderApps(folder)
            guard let index = apps.firstIndex(of: appID) else { return }
            let capacity = folderMetrics(apps.count).capacity
            folderGridSelection = index % capacity
            let target = index / capacity
            if folderPager.page != target { folderPager.reset(to: target) }
        case .search:
            break
        }
    }

    private func requestFocus(_ target: LauncherFocusTarget) {
        focusSequence &+= 1
        focusRequest = LauncherFocusRequest(target: target, token: focusSequence)
    }

    private func motionAnimation(_ animation: Animation) -> Animation? {
        accessibilityReduceMotion ? nil : animation
    }

    private func announceAccessibility(_ message: String) {
        lastAccessibilityAnnouncement = message
        guard NSWorkspace.shared.isVoiceOverEnabled, let application = NSApp else { return }
        NSAccessibility.post(
            element: application,
            notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    func title(of entry: Entry) -> String {
        switch entry {
        case .app(let id): return catalog[id]?.name ?? id
        case .folder(let f): return f.name.isEmpty ? L10n.text("folder.untitled") : f.name
        }
    }

    // MARK: Lifecycle

    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true
        isLoadingInitialLayout = true
        let defaults = UserDefaults.standard
        if defaults.integer(forKey: "columns") > 0 {
            cols = min(max(defaults.integer(forKey: "columns"), 3), 12)
        }
        if defaults.integer(forKey: "rows") > 0 {
            rows = min(max(defaults.integer(forKey: "rows"), 2), 10)
        }
        bootstrapTask = Task { [weak self] in await self?.loadInitialLayout() }
    }

    private func loadInitialLayout() async {
        var shouldImportLaunchpad = false
        do {
            if let loaded = try await repository.load() {
                pages = loaded.snapshot.pages
                preferredURLs = loaded.snapshot.preferredURLs
                layoutRecovery = loaded.snapshot.recovery
                switch loaded.source {
                case .primary:
                    layoutOrigin = .repository
                case .legacy:
                    layoutOrigin = .legacyRepository
                case .backup:
                    layoutOrigin = .repository
                    reportError(
                        title: L10n.text("error.layoutRecovered.title"),
                        message: L10n.format(
                            "error.layoutRecovered.message",
                            loaded.preservedPrimaryURL?.path ?? L10n.text("error.originalLocation")
                        )
                    )
                }
            } else {
                shouldImportLaunchpad = true
            }
        } catch {
            // A failed read never becomes an automatic write. The original file
            // stays available for manual recovery until the user explicitly edits.
            layoutOrigin = .failed
            reportError(
                title: L10n.text("error.layoutLoad.title"),
                message: L10n.format("error.layoutLoad.message", error.localizedDescription)
            )
        }

        if shouldImportLaunchpad {
            let legacy = await Task.detached(priority: .utility) {
                LegacyLaunchpad.importLayout()
            }.value
            if Task.isCancelled { return }
            if let legacy {
                pages = legacy
                layoutOrigin = .launchpad
            }
        }
        guard !Task.isCancelled else { return }
        isLoadingInitialLayout = false
        refreshCatalog()
    }

    /// AppDelegate's directory watcher debounces filesystem events, then enters
    /// here. AppCatalogService owns all background enumeration and only emits a
    /// committed latest generation; LaunchpadState independently rejects stale UI commits.
    func refreshCatalog() {
        guard !isLoadingInitialLayout else { return }
        let generation = session.beginScan()
        isRefreshingCatalog = true
        lastCatalogRefresh = .now
        // On a cold start the in-memory catalog is still empty. The persisted
        // per-Bundle-ID preference must therefore drive the very first scan.
        catalogService.refresh(layoutURLs: preferredURLs) { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handleCatalogRefresh(result, generation: generation)
            }
        }
    }

    private func handleCatalogRefresh(_ result: CatalogRefreshResult, generation: Generation) {
        guard session.isCurrent(generation) else { return }
        isRefreshingCatalog = false
        switch result {
        case .committed(let snapshot):
            if drag != nil {
                pendingCatalog = PendingCatalog(snapshot: snapshot, generation: generation)
            } else {
                publishCatalog(snapshot)
            }
        case .failed(let failure):
            reportError(
                title: L10n.text("error.scan.title"),
                message: L10n.format("error.scan.message", failure.errorDescription ?? "")
            )
        case .superseded:
            break
        }
    }

    private func publishCatalog(_ snapshot: CatalogSnapshot) {
        let isFirstSnapshot = !hasCommittedCatalog
        guard isFirstSnapshot || snapshot.applicationsByID != catalogApplications else { return }
        hasCommittedCatalog = true
        let previousPages = pages
        let previousRecovery = layoutRecovery
        let previousPreferredURLs = preferredURLs
        let previousApplications = catalogApplications
        catalogApplications = snapshot.applicationsByID
        visibleIconImages = visibleIconImages.filter { id, _ in
            guard let old = previousApplications[id], let new = catalogApplications[id] else { return false }
            return CatalogIconKey(application: old) == CatalogIconKey(application: new)
        }
        catalog = Dictionary(uniqueKeysWithValues: snapshot.applications.map { ($0.id, $0.appInfo) })
        searchIndex = Search.Index(snapshot.applications.map(\.appInfo))
        for application in snapshot.applications {
            preferredURLs[application.id] = application.url
        }

        let nextPages: [[Entry]]
        if isFirstSnapshot, layoutOrigin == .empty || layoutOrigin == .failed {
            nextPages = Layout.defaultLayout(snapshot.applications.map(\.appInfo), capacity: capacity)
        } else {
            let reconciliation = Layout.reconcileWithRecovery(
                pages,
                catalog: catalog,
                capacity: capacity,
                recovery: layoutRecovery
            )
            nextPages = reconciliation.pages
            layoutRecovery = reconciliation.recovery
        }
        if nextPages != previousPages {
            withAnimation(motionAnimation(reflowSpring)) { pages = nextPages }
        }
        clampPages()
        reconcileFolderPresentation()
        refreshSearchResults()
        synchronizeIconVisibility()
        if visibility == .hidden {
            for id in mainPageIconIDs() {
                if let app = catalogApplications[id] { iconService.requestIcon(for: app, priority: .prefetch) }
            }
        }

        let contentChanged = nextPages != previousPages
            || layoutRecovery != previousRecovery
            || preferredURLs != previousPreferredURLs
        let shouldSave: Bool
        if layoutOrigin == .failed {
            shouldSave = false
        } else if isFirstSnapshot {
            shouldSave = layoutOrigin != .repository || contentChanged
        } else {
            shouldSave = contentChanged
        }
        if isFirstSnapshot, layoutOrigin != .failed { layoutOrigin = .repository }
        if shouldSave { scheduleSave(userInitiated: false) }
    }

    private func finishPendingCatalog() {
        guard drag == nil, let pending = pendingCatalog else { return }
        pendingCatalog = nil
        session.commit(pending.generation) { publishCatalog(pending.snapshot) }
    }

    func importLegacyLayout() {
        Task { [weak self] in
            let legacy = await Task.detached(priority: .utility) {
                LegacyLaunchpad.importLayout()
            }.value
            guard let self, !Task.isCancelled else { return }
            guard let legacy else {
                reportError(
                    title: L10n.text("error.launchpadUnavailable.title"),
                    message: L10n.text("error.launchpadUnavailable.message")
                )
                return
            }
            let reconciliation = Layout.reconcileWithRecovery(
                legacy,
                catalog: self.catalog,
                capacity: self.capacity,
                recovery: LayoutRecovery()
            )
            withAnimation(motionAnimation(reflowSpring)) {
                self.layoutRecovery = reconciliation.recovery
                self.pages = reconciliation.pages
                self.main.reset(to: 0)
                self.session.setPage(0)
            }
            self.reconcileFolderPresentation()
            scheduleSave()
        }
    }

    func resetLayout() {
        withAnimation(motionAnimation(reflowSpring)) {
            layoutRecovery = LayoutRecovery()
            pages = Layout.defaultLayout(Array(catalog.values), capacity: capacity)
            main.reset(to: 0)
            session.setPage(0)
        }
        reconcileFolderPresentation()
        scheduleSave()
    }

    @discardableResult
    func prepareToShow() -> Generation {
        let opening = session.present()
        latestLaunchRequest = nil
        if drag != nil { cancelDrag() }
        if openFolderID != nil { _ = session.closeFolder() }
        if isSearching {
            setQuery("")
        } else {
            results = []
            gridSelection = nil
        }
        optionHeld = false
        folderGridSelection = nil
        keyboardFocus = nil
        search.reset(to: 0)
        folderPager.reset(to: 0)
        main.reset(to: main.page)
        clampPages()
        focusToken &+= 1
        requestFocus(.search)
        synchronizeIconVisibility()
        if !hasCommittedCatalog && !isRefreshingCatalog { refreshCatalog() }
        return opening
    }

    func animateIn(
        _ opening: Generation,
        performanceOpening: PerformanceProbe.Opening? = nil
    ) {
        withAnimation(.easeOut(duration: accessibilityReduceMotion ? 0.12 : 0.24)) {
            appearance = 1
        } completion: { [weak self] in
            self?.completeOpeningAnimation(opening, performanceOpening: performanceOpening)
        }
    }

    /// Separate from the SwiftUI scheduler so generation/completion behavior can
    /// be verified without creating views or running a GUI animation in tests.
    @discardableResult
    func completeOpeningAnimation(
        _ opening: Generation,
        performanceOpening: PerformanceProbe.Opening? = nil
    ) -> Bool {
        guard session.completePresentation(opening) else { return false }
        if let performanceOpening {
            performanceProbe.markAnimationComplete(performanceOpening)
        }
        // Watches cover directory changes. Check for in-place bundle edits only
        // after an opening settles, and skip publication when nothing changed.
        if !isRefreshingCatalog, let lastCatalogRefresh,
           lastCatalogRefresh.duration(to: .now) >= .seconds(30) {
            refreshCatalog()
        }
        return true
    }

    func hide(launching: Bool = false) {
        guard session.visibility != .hidden, session.visibility != .dismissing else { return }
        let dismissal = session.dismiss()
        stopDragTracking()
        let duration = accessibilityReduceMotion ? 0.12 : (launching ? 0.22 : 0.16)
        withAnimation(.easeIn(duration: duration)) {
            appearance = 0
        } completion: { [weak self] in
            self?.finishDismissal(dismissal)
        }
    }

    /// Closes without the fade for an active Space change or an imminent screen change.
    func hideNow() {
        guard session.visibility != .hidden else { return }
        let dismissal = session.dismiss()
        appearance = 0
        finishDismissal(dismissal)
    }

    private func finishDismissal(_ dismissal: Generation) {
        guard session.completeDismissal(dismissal) else { return }
        onHide?()
        clearTemporaryPresentation()
    }

    private func clearTemporaryPresentation() {
        latestLaunchRequest = nil
        resetScrollGesture()
        cancelDrag()
        results = []
        gridSelection = nil
        folderGridSelection = nil
        keyboardFocus = nil
        optionHeld = false
        search.reset(to: 0)
        folderPager.reset(to: 0)
        transientVisibleIconIDs.removeAll()
        activeWallpaperGeneration = nil
        wallpaperCoordinator.cancel()
        synchronizeIconVisibility()
    }

    private func clampPages() {
        let last = max(0, pages.count - 1)
        let page = min(max(0, main.page), last)
        if main.page != page || main.position < 0 || main.position > CGFloat(last) {
            main.reset(to: page)
        }
        session.setPage(page)
    }

    /// UI edits only generate an immutable value here. The repository performs
    /// encoding and atomic file I/O off MainActor after the 500 ms debounce.
    private func scheduleSave(userInitiated: Bool = true) {
        guard acceptsLayoutUpdates else { return }
        if userInitiated, layoutOrigin == .failed { layoutOrigin = .repository }
        needsSave = true
        saveSequence &+= 1
        let sequence = saveSequence
        let snapshot = PendingSave(
            pages: pages,
            preferredURLs: preferredURLs,
            recovery: layoutRecovery
        )
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                try await self?.persist(snapshot, sequence: sequence)
            } catch is CancellationError {
                return
            } catch {
                self?.handlePersistenceError(error, sequence: sequence)
            }
        }
    }

    private func persist(_ snapshot: PendingSave, sequence: UInt64) async throws {
        _ = try await repository.update(
            snapshot.pages,
            preferredURLs: snapshot.preferredURLs,
            recovery: snapshot.recovery
        )
        // update starts the single writer; flush surfaces write failures instead
        // of silently losing them in a detached task.
        _ = try await repository.flush()
        if sequence == saveSequence { needsSave = false }
    }

    /// applicationShouldTerminate calls this before replying. A canceled
    /// debounce is submitted explicitly, then finish drains the highest revision.
    func finishPersistence() async -> Error? {
        acceptsLayoutUpdates = false
        bootstrapTask?.cancel()
        saveSequence &+= 1
        saveTask?.cancel()
        do {
            if needsSave {
                _ = try await repository.update(
                    pages,
                    preferredURLs: preferredURLs,
                    recovery: layoutRecovery
                )
            }
            _ = try await repository.finish()
            needsSave = false
            return nil
        } catch {
            acceptsLayoutUpdates = true
            return error
        }
    }

    private func handlePersistenceError(_ error: Error, sequence: UInt64) {
        guard sequence == saveSequence else { return }
        needsSave = true
        reportError(
            title: L10n.text("error.layoutSave.title"),
            message: L10n.format("error.layoutSave.message", error.localizedDescription)
        )
    }

    private func reportError(title: String, message: String, retryApplication: AppInfo? = nil) {
        NSLog("MyRelaunch: %@: %@", title, message)
        alert = AlertContent(title: title, message: message, retryApplication: retryApplication)
    }

    func dismissAlert() { alert = nil }

    func retryFailedLaunch() {
        guard let app = alert?.retryApplication else { return }
        alert = nil
        launch(app)
    }

    // MARK: Actions

    func setQuery(_ q: String) {
        guard q != query else { return }
        if q.isEmpty != query.isEmpty { resetScrollGesture() }
        _ = session.setQuery(q)
        search.reset(to: 0)
        selection = q.isEmpty ? nil : 0
        if q.isEmpty { requestFocus(.search) }
        refreshSearchResults()
        synchronizeIconVisibility()
    }

    private func refreshSearchResults() {
        // Equal text returns the current search token. Ranking happens once for
        // this query/catalog pair; `results` is then a stored observable value.
        let generation = session.setQuery(query)
        let revision = session.queryRevision
        let ranked = searchIndex.rank(query)
        session.commitSearch(generation, queryRevision: revision) {
            results = ranked
            if !query.isEmpty { announceAccessibility(L10n.searchResults(ranked.count)) }
        }
    }

    func activate(_ entry: Entry) {
        guard drag == nil, !optionHeld else { return }
        switch entry {
        case .app(let id): if let app = catalog[id] { launch(app) }
        case .folder(let f): openFolder(f.id)
        }
    }

    func launch(_ app: AppInfo) {
        launchSequence &+= 1
        let request = LaunchRequest(
            token: launchSequence,
            opening: session.currentOpeningGeneration
        )
        latestLaunchRequest = request
        if alert?.retryApplication != nil { alert = nil }

        launcher.launch(app) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self,
                      self.latestLaunchRequest == request,
                      self.session.isCurrent(request.opening)
                else { return }
                self.latestLaunchRequest = nil
                switch result {
                case .success:
                    self.hide(launching: true)
                case .failure(let error):
                    // Do not clear the query/page or dismiss on current failure.
                    self.reportError(
                        title: L10n.format("error.launch.title", app.name),
                        message: error.localizedDescription,
                        retryApplication: app
                    )
                }
            }
        }
    }

    func reveal(_ id: String) {
        guard let app = catalog[id] else { return }
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
        hide()
    }

    func openFolder(_ id: UUID) {
        guard let folder = Layout.folder(id, in: pages), !folder.apps.isEmpty else { return }
        resetScrollGesture()
        folderPager.reset(to: 0)
        gridSelection = nil
        folderGridSelection = 0
        withAnimation(motionAnimation(.spring(response: 0.34, dampingFraction: 0.86))) { session.openFolder(id) }
        if let first = folder.apps.first {
            requestFocus(.entry(Entry.app(first).id))
        } else {
            requestFocus(.folderName)
        }
        synchronizeIconVisibility()
    }

    func closeFolder(focusing fallbackEntryID: String? = nil) {
        guard let id = openFolderID else { return }
        resetScrollGesture()
        withAnimation(motionAnimation(.spring(response: 0.3, dampingFraction: 0.9))) { _ = session.closeFolder() }
        folderGridSelection = nil
        folderPager.reset(to: 0)
        clampPages()

        let folderEntryID = Entry.folder(Folder(id: id, name: "", apps: [])).id
        let focusEntryID = [fallbackEntryID, folderEntryID].compactMap { $0 }.first {
            Layout.locate($0, in: displayPages) != nil
        }
        if let focusEntryID, let location = Layout.locate(focusEntryID, in: displayPages) {
            main.reset(to: location.page)
            session.setPage(location.page)
            gridSelection = location.index
            requestFocus(.entry(focusEntryID))
        } else if displayPages.indices.contains(main.page), let first = displayPages[main.page].first {
            gridSelection = 0
            requestFocus(.entry(first.id))
        } else {
            gridSelection = nil
            requestFocus(.search)
        }
        synchronizeIconVisibility()
    }

    /// Repairs all transient folder state after any operation which can change
    /// folder contents. In particular, a removed last item on page N must not
    /// leave an empty panel pointing at a page which no longer exists.
    private func reconcileFolderPresentation(preferredEntryID: String? = nil) {
        guard let id = openFolderID else {
            folderPager.reset(to: folderPager.page)
            return
        }
        guard let folder = Layout.folder(id, in: pages), !folder.apps.isEmpty else {
            closeFolder(focusing: preferredEntryID)
            return
        }

        let apps = folderApps(folder)
        let metrics = folderMetrics(apps.count)
        let oldPage = folderPager.page
        let page = min(max(0, oldPage), metrics.pages - 1)
        folderPager.reset(to: page)
        let start = page * metrics.capacity
        let onPage = max(0, min(metrics.capacity, apps.count - start))
        if folderGridSelection != nil {
            folderGridSelection = min(folderGridSelection ?? 0, max(0, onPage - 1))
        }

        var needsFocusRepair = oldPage != page
        if case .entry(let focusedID) = keyboardFocus {
            needsFocusRepair = needsFocusRepair || !apps.contains { Entry.app($0).id == focusedID }
        }
        if needsFocusRepair, onPage > 0 {
            let slot = min(folderGridSelection ?? 0, onPage - 1)
            folderGridSelection = slot
            requestFocus(.entry(Entry.app(apps[start + slot]).id))
        }
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        layoutRecovery.markEdited()
        pages = Layout.updateFolder(id, in: pages) { $0.name = String(trimmed.prefix(80)) }
        reconcileFolderPresentation()
        synchronizeIconVisibility()
        scheduleSave()
    }

    func removeFromFolder(_ app: String, folder id: UUID) {
        let appName = catalog[app]?.name ?? app
        let folderName = Layout.folder(id, in: pages).map { title(of: .folder($0)) } ?? L10n.text("folder.untitled")
        layoutRecovery.markEdited()
        withAnimation(motionAnimation(reflowSpring)) {
            var p = Layout.updateFolder(id, in: pages) { $0.apps.removeAll { $0 == app } }
            p = Layout.dissolve(folder: id, in: p)
            p[p.count - 1].append(.app(app))
            pages = Layout.normalize(p, capacity: capacity, removeEmpty: true)
        }
        reconcileFolderPresentation(preferredEntryID: Entry.app(app).id)
        announceAccessibility(L10n.format("accessibility.removedFromFolder", appName, folderName))
        synchronizeIconVisibility()
        scheduleSave()
    }

    func ungroup(_ id: UUID) {
        guard let loc = Layout.locate("folder:" + id.uuidString, in: pages),
              case .folder(let f) = pages[loc.page][loc.index] else { return }
        layoutRecovery.markEdited()
        withAnimation(motionAnimation(reflowSpring)) {
            var p = pages
            p[loc.page].replaceSubrange(loc.index...loc.index, with: f.apps.map { .app($0) })
            pages = Layout.normalize(p, capacity: capacity, removeEmpty: true)
        }
        reconcileFolderPresentation(preferredEntryID: f.apps.first.map { Entry.app($0).id })
        announceAccessibility(L10n.format("accessibility.ungroupedFolder", title(of: .folder(f))))
        synchronizeIconVisibility()
        scheduleSave()
    }

    func backgroundClicked() {
        if openFolderID != nil { closeFolder() } else { hide() }
    }

    // MARK: Wallpaper

    func refreshWallpaper(for screen: NSScreen, appearance: NSAppearance) {
        guard !isHiding else { return }
        let generation = session.beginWallpaper()
        activeWallpaperGeneration = generation
        wallpaperCoordinator.refresh(
            for: screen,
            appearance: appearance,
            sessionGeneration: generation.rawValue
        )
    }

    func invalidateWallpaper() {
        activeWallpaperGeneration = nil
        wallpaperCoordinator.cancel()
        wallpaper = nil
        wallpaperLuminance = nil
    }

    private func publishWallpaper(_ result: DesktopWallpaperResult?, generation rawValue: UInt64) {
        guard let generation = activeWallpaperGeneration, generation.rawValue == rawValue else { return }
        session.commit(generation) {
            wallpaper = result?.image
            wallpaperLuminance = result?.luminance.average
        }
    }

    // MARK: Visible real icons

    func iconImage(for applicationID: String) -> NSImage? {
        visibleIconImages[applicationID]
    }

    func iconDidAppear(_ applicationID: String) {
        transientVisibleIconIDs.insert(applicationID)
        if !currentVisibleIconIDs.contains(applicationID) { synchronizeIconVisibility() }
    }

    func iconDidDisappear(_ applicationID: String) {
        transientVisibleIconIDs.remove(applicationID)
        synchronizeIconVisibility()
    }

    private func synchronizeIconVisibility() {
        if isHiding { return }
        var ids = Set<String>()
        if session.visibility == .presenting || session.visibility == .visible {
            if let folder = openFolder {
                let apps = folderApps(folder)
                let metrics = folderMetrics(apps.count)
                let start = folderPager.page * metrics.capacity
                if start < apps.count {
                    ids.formUnion(apps[start..<min(start + metrics.capacity, apps.count)])
                }
            } else if isSearching {
                let start = search.page * capacity
                if start < results.count {
                    ids.formUnion(results[start..<min(start + capacity, results.count)].map(\.id))
                }
            } else {
                ids.formUnion(mainPageIconIDs())
            }
            ids.formUnion(transientVisibleIconIDs)
        }
        ids = ids.intersection(catalogApplications.keys)
        if ids != currentVisibleIconIDs {
            currentVisibleIconIDs = ids
            visibleIconImages = visibleIconImages.filter { ids.contains($0.key) }
            iconService.updateVisibleIDs(ids)
        }
        for id in ids where visibleIconImages[id] == nil {
            guard let application = catalogApplications[id] else { continue }
            if let image = iconService.cachedImage(for: application) {
                visibleIconImages[id] = image
            } else {
                requestIcon(application)
            }
        }
    }

    private func mainPageIconIDs() -> [String] {
        let shown = displayPages
        guard shown.indices.contains(main.page) else { return [] }
        return shown[main.page].flatMap { entry in
            switch entry {
            case .app(let id): return [id]
            case .folder(let folder): return Array(folder.apps.prefix(4))
            }
        }
    }

    private func requestIcon(_ application: CatalogApplication) {
        iconService.requestIcon(for: application, priority: .visible) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self,
                      case .success(let icon) = result,
                      currentVisibleIconIDs.contains(application.id),
                      catalogApplications[application.id].map({ CatalogIconKey(application: $0) }) == icon.key
                else { return }
                visibleIconImages[application.id] = icon.image
            }
        }
    }

    // MARK: Keyboard

    /// Returns true when the key was consumed. Marked IME text and focused
    /// editing/pager controls always get the first opportunity to handle input.
    func handleKey(_ e: NSEvent) -> Bool {
        let hasMarkedText = (e.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
        return handleKey(e, hasMarkedText: hasMarkedText)
    }

    func handleKey(_ e: NSEvent, hasMarkedText: Bool) -> Bool {
        if hasMarkedText { return false }
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        switch e.keyCode {
        case 53: escape(); return true
        case 12 where cmd, 13 where cmd: hide(); return true // ⌘Q / ⌘W close, like Launchpad
        case 48: return false // Tab / Shift-Tab follow SwiftUI's focus chain.
        default: break
        }
        if drag != nil { return false }

        if keyboardFocus == .folderName {
            if e.keyCode == 125 { moveSelection(dy: 1); return true }
            return false
        }
        if keyboardFocus == .pageDots { return false }
        if e.window?.firstResponder is NSTextView, keyboardFocus == nil { return false }

        if keyboardFocus == .search {
            if e.keyCode == 123 || e.keyCode == 124 { return false }
            if isSearching, e.keyCode == 36 || e.keyCode == 76 {
                return activateSelection()
            }
        }
        if case .entry(_) = keyboardFocus, e.keyCode == 36 || e.keyCode == 76 { return false }
        if case .searchResult(_) = keyboardFocus, e.keyCode == 36 || e.keyCode == 76 { return false }

        switch e.keyCode {
        case 36, 76: return activateSelection()
        case 123:
            if cmd { flip(-1) } else { moveSelection(dx: -1) }
            return true
        case 124:
            if cmd { flip(1) } else { moveSelection(dx: 1) }
            return true
        case 125: moveSelection(dy: 1); return true
        case 126: moveSelection(dy: -1); return true
        default: return false
        }
    }

    private func escape() {
        if drag != nil { cancelDrag() }
        else if openFolderID != nil { closeFolder() }
        else if isSearching { setQuery("") }
        else if optionHeld { optionHeld = false }
        else { hide() }
    }

    private var activeListCount: (page: Int, pages: Int, onPage: Int) {
        if activeContext == .folder, let folder = openFolder {
            let apps = folderApps(folder)
            let metrics = folderMetrics(apps.count)
            let start = folderPager.page * metrics.capacity
            let count = start < apps.count ? min(metrics.capacity, apps.count - start) : 0
            return (folderPager.page, metrics.pages, count)
        }
        let p = displayPages
        return (main.page, p.count, p.indices.contains(main.page) ? p[main.page].count : 0)
    }

    private func moveSelection(dx: Int = 0, dy: Int = 0) {
        if activeContext == .search {
            moveSearchSelection(by: dy != 0 ? dy : dx)
            return
        }
        let context = activeContext
        let (page, pageCount, n) = activeListCount
        guard n > 0 else { return }
        guard let s = selection else {
            selection = 0
            focusSelectedEntry(context)
            return
        }
        if dy != 0 {
            let columns = context == .folder ? folderMetrics(openFolder.map { folderApps($0).count } ?? 0).cols : cols
            let t = s + dy * columns
            if t >= 0 && t < n { selection = t }
            focusSelectedEntry(context)
            return
        }
        let t = s + dx
        if t < 0 {
            if page > 0 {
                setPage(page - 1, ctx: context)
                selection = activeListCount.onPage - 1
            }
        } else if t >= n {
            if page < pageCount - 1 {
                setPage(page + 1, ctx: context)
                selection = 0
            }
        } else {
            selection = t
        }
        focusSelectedEntry(context)
    }

    private func focusSelectedEntry(_ context: PagerContext) {
        guard let selected = selection else { return }
        switch context {
        case .main:
            guard displayPages.indices.contains(main.page), displayPages[main.page].indices.contains(selected) else { return }
            requestFocus(.entry(displayPages[main.page][selected].id))
        case .folder:
            guard let folder = openFolder else { return }
            let apps = folderApps(folder)
            let index = folderPager.page * folderMetrics(apps.count).capacity + selected
            guard apps.indices.contains(index) else { return }
            requestFocus(.entry(Entry.app(apps[index]).id))
        case .search:
            break
        }
    }

    private func moveSearchSelection(by step: Int) {
        guard !results.isEmpty, step != 0 else { return }
        let current = search.page * capacity + (selection ?? 0)
        // Search is one vertical list: both arrow directions move by one result,
        // wrapping at the ends, rather than jumping by the grid column count.
        let next = (current + step + results.count) % results.count
        selectSearchResult(at: next)
        if case .searchResult(_) = keyboardFocus { requestFocus(.searchResult(results[next].id)) }
    }

    func selectSearchResult(at index: Int) {
        guard results.indices.contains(index) else { return }
        search.reset(to: index / capacity)
        selection = index % capacity
        synchronizeIconVisibility()
    }

    @discardableResult
    private func activateSelection() -> Bool {
        if activeContext == .folder, let folder = openFolder, let selected = selection {
            let apps = folderApps(folder)
            let index = folderPager.page * folderMetrics(apps.count).capacity + selected
            guard apps.indices.contains(index), let app = catalog[apps[index]] else { return false }
            launch(app)
            return true
        }
        if isSearching {
            let index = search.page * capacity + (selection ?? 0)
            guard results.indices.contains(index) else { return false }
            launch(results[index])
            return true
        }
        guard let selected = selection, displayPages.indices.contains(main.page),
              displayPages[main.page].indices.contains(selected) else { return false }
        activate(displayPages[main.page][selected])
        return true
    }

    private func flip(_ dir: Int) {
        let context = activeContext
        guard context != .search else { return }
        setPage(pager(context).page + dir, ctx: context)
        selection = nil
    }

    // MARK: Paging

    var activeContext: PagerContext {
        if openFolderID != nil { return .folder }
        return isSearching ? .search : .main
    }

    func pager(_ ctx: PagerContext) -> Pager {
        switch ctx {
        case .main: return main
        case .search: return search
        case .folder: return folderPager
        }
    }

    func pageCount(_ ctx: PagerContext) -> Int {
        switch ctx {
        case .main: return mainPageCount
        case .search: return max(1, (results.count + capacity - 1) / capacity)
        case .folder: return openFolder.map { folderMetrics(folderApps($0).count).pages } ?? 1
        }
    }

    private func pageWidth(_ ctx: PagerContext) -> CGFloat {
        if ctx == .folder, let f = openFolder { return folderMetrics(folderApps(f).count).pageW }
        return size.width
    }

    func setPage(_ p: Int, ctx: PagerContext, animated: Bool = true) {
        let target = max(0, min(p, pageCount(ctx) - 1))
        let pg = pager(ctx)
        let changed = pg.page != target
        if scroll.context == ctx { scroll.context = nil }
        pg.settle(to: target, animated: animated && !accessibilityReduceMotion)
        if ctx == .main { session.setPage(target) }
        if ctx == .main, var d = drag, let ins = d.insert, ins.page != target {
            d.insert = nil
            withAnimation(motionAnimation(reflowSpring)) { drag = d }
        }
        if changed { announceAccessibility(L10n.page(target + 1, count: pageCount(ctx))) }
        synchronizeIconVisibility()
    }

    /// Trackpad: content follows the fingers with rubber-banding at the ends
    /// and snaps by distance or flick velocity. Mouse wheel: one page per notch.
    /// Search returns false so SwiftUI's result ScrollView receives the wheel.
    @discardableResult
    func handleScroll(_ e: NSEvent) -> Bool {
        let ctx = activeContext
        guard ctx != .search else { return false }
        let pg = pager(ctx)
        guard e.hasPreciseScrollingDeltas else {
            let d = abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX) ? e.scrollingDeltaY : e.scrollingDeltaX
            guard abs(d) > 0.1, e.timestamp - scroll.lastWheel > 0.3 else { return true }
            scroll.lastWheel = e.timestamp
            setPage(pg.page + (d < 0 ? 1 : -1), ctx: ctx)
            return true
        }
        if !e.momentumPhase.isEmpty { return true }

        if e.phase.contains(.began) {
            pg.beginTracking()
            scroll = ScrollTracker(
                context: ctx,
                startPosition: pg.position,
                lastTime: e.timestamp,
                lastWheel: scroll.lastWheel
            )
        }
        guard scroll.context == ctx else { return true }
        let w = pageWidth(ctx)

        if e.phase.contains(.changed) {
            let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
            let d = abs(dx) >= abs(dy) ? dx : dy
            scroll.raw += d
            let dt = max(e.timestamp - scroll.lastTime, 1.0 / 240)
            scroll.velocity = scroll.velocity * 0.5 + (d / dt) * 0.5
            scroll.lastTime = e.timestamp
            pg.trackPosition(Pager.draggedPosition(
                start: scroll.startPosition,
                translation: scroll.raw,
                width: w,
                pageCount: pageCount(ctx)
            ))
        }

        if e.phase.contains(.cancelled) {
            setPage(pg.page, ctx: ctx)
        } else if e.phase.contains(.ended) {
            let target = Pager.targetPage(
                start: scroll.startPosition,
                current: pg.position,
                translation: scroll.raw,
                width: w,
                velocity: scroll.velocity,
                pageCount: pageCount(ctx)
            )
            setPage(target, ctx: ctx)
        }
        return true
    }

    private func resetScrollGesture() {
        let context = scroll.context ?? activeContext
        scroll.context = nil
        let pager = pager(context)
        pager.reset(to: pager.page)
    }

    // MARK: Drag and drop

    private var dragIconCenter: CGPoint {
        guard let d = drag else { return dragLocation }
        return CGPoint(x: dragLocation.x - d.grab.width, y: dragLocation.y - d.grab.height)
    }

    private func mainIconCenter(of id: String, in pages: [[Entry]]) -> CGPoint? {
        guard let loc = Layout.locate(id, in: pages) else { return nil }
        let m = metrics
        let c = m.iconCenter(loc.index)
        return CGPoint(x: c.x + (CGFloat(loc.page) - main.position) * m.W, y: c.y)
    }

    private func folderIconCenter(index: Int, count: Int) -> CGPoint {
        let fm = folderMetrics(count)
        let c = fm.iconCenter(index % fm.capacity)
        return CGPoint(x: c.x + (CGFloat(index / fm.capacity) - folderPager.position) * fm.pageW, y: c.y)
    }

    /// Called by the cell's DragGesture. Only the first call matters: from
    /// then on an event monitor tracks the mouse, so the drag survives the
    /// cell moving to another page or out of a folder.
    func dragGesture(entry: Entry, origin: Origin, start: CGPoint, current: CGPoint) {
        guard drag == nil, session.visibility != .hidden, !isHiding, origin != .search else { return }
        var state: DragState
        let center: CGPoint
        switch origin {
        case .main:
            guard let loc = Layout.locate(entry.id, in: pages),
                  let c = mainIconCenter(of: entry.id, in: pages) else { return }
            var base = pages
            base[loc.page].remove(at: loc.index)
            center = c
            state = DragState(entry: entry, origin: .main, mode: .main, grab: .zero,
                              basePages: base, insert: Slot(page: loc.page, index: loc.index))
        case .folder(let fid):
            guard case .app(let a) = entry, let f = openFolder, f.id == fid,
                  let idx = f.apps.firstIndex(of: a) else { return }
            var rest = f.apps
            rest.remove(at: idx)
            center = folderIconCenter(index: idx, count: f.apps.count)
            state = DragState(entry: entry, origin: origin, mode: origin, grab: .zero,
                              basePages: pages, folderBase: rest, folderInsert: idx,
                              originFolderPage: folderPager.page)
        case .search:
            return
        }
        state.grab = CGSize(width: start.x - center.x, height: start.y - center.y)
        selection = nil
        pending = .none
        dragLocation = current
        dragGeneration = session.beginDrag()
        drag = state
        installDragMonitor()
    }

    private func installDragMonitor() {
        removeDragMonitor()
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] e in
            guard let self, let win = e.window else { return e }
            let p = CGPoint(x: e.locationInWindow.x, y: win.frame.height - e.locationInWindow.y)
            if self.dragLocation != p { self.dragMoved(to: p) }
            if e.type == .leftMouseUp { self.endDrag() }
            return e
        }
    }

    private func removeDragMonitor() {
        if let m = dragMonitor { NSEvent.removeMonitor(m) }
        dragMonitor = nil
    }

    func dragMoved(to p: CGPoint) {
        guard let d = drag, !d.landing else { return }
        dragLocation = p
        switch d.mode {
        case .main:
            evaluateMain()
        case .folder(let fid):
            let fm = folderMetrics(d.folderBase.count + 1)
            if fm.panelRect.insetBy(dx: -24, dy: -24).contains(p) {
                evaluateFolder(fm)
            } else {
                leaveFolder(fid)
                evaluateMain()
            }
        case .search:
            break
        }
    }

    private func evaluateMain() {
        guard let d = drag else { return }
        let m = metrics
        if dragLocation.x < m.edgeZone { scheduleEdgeFlip(-1); propose(.none); return }
        if dragLocation.x > m.W - m.edgeZone { scheduleEdgeFlip(1); propose(.none); return }
        cancelEdgeFlip()

        let p = dragIconCenter
        guard let slot = m.slot(at: p) else { propose(.none); return }
        let page = main.page
        let shown = displayPages
        let items = shown.indices.contains(page) ? shown[page] : []
        if slot < items.count {
            let e = items[slot]
            let c = m.iconCenter(slot)
            if e.id == d.entry.id {
                propose(.none)
            } else if d.entry.isApp, hypot(p.x - c.x, p.y - c.y) < m.iconSize * 0.3 {
                propose(.merge(e.id))
            } else {
                propose(.reflow(Slot(page: page, index: slot)))
            }
        } else {
            let baseCount = d.basePages.indices.contains(page) ? d.basePages[page].count : 0
            propose(.reflow(Slot(page: page, index: baseCount)))
        }
    }

    private func evaluateFolder(_ fm: FolderMetrics) {
        let edgeWidth = max(24, min(48, fm.pageW * 0.08))
        if dragLocation.x < fm.panelRect.minX + edgeWidth {
            scheduleEdgeFlip(-1)
            propose(.none)
            return
        }
        if dragLocation.x > fm.panelRect.maxX - edgeWidth {
            scheduleEdgeFlip(1)
            propose(.none)
            return
        }
        cancelEdgeFlip()
        guard let d = drag, let slot = fm.slot(at: dragIconCenter) else { propose(.none); return }
        propose(.folder(min(folderPager.page * fm.capacity + slot, d.folderBase.count)))
    }

    /// Changes apply only once the pointer rests briefly, so sweeping across
    /// icons doesn't churn the grid and an icon stays put long enough to be
    /// dropped onto (creating a folder). Moving re-arms the timer.
    private func propose(_ c: Candidate) {
        let moved = hypot(dragLocation.x - pendingAnchor.x, dragLocation.y - pendingAnchor.y)
        guard c != pending || moved > 6 else { return }
        pendingAnchor = dragLocation
        let changed = c != pending
        pending = c
        if !changed {
            if case .none = c { return }
            rearm(c, delay: c.isMerge ? 0.2 : 0.16)
            return
        }
        pendingWork?.cancel()
        if var d = drag, let t = d.mergeTarget, c != .merge(t) {
            d.mergeTarget = nil
            withAnimation(motionAnimation(.easeOut(duration: 0.15))) { drag = d }
        }
        if case .none = c { return }
        rearm(c, delay: c.isMerge ? 0.2 : 0.16)
    }

    private func rearm(_ c: Candidate, delay: Double) {
        pendingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.commit(c) }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func commit(_ c: Candidate) {
        guard pending == c, var d = drag, !d.landing else { return }
        switch c {
        case .reflow(let s): d.insert = s; d.mergeTarget = nil
        case .merge(let id): d.mergeTarget = id
        case .folder(let i): d.folderInsert = i
        case .none: return
        }
        withAnimation(motionAnimation(reflowSpring)) { drag = d }
    }

    static func edgePageTarget(currentPage: Int, direction: Int, pageCount: Int) -> Int? {
        guard direction != 0 else { return nil }
        let target = currentPage + (direction < 0 ? -1 : 1)
        return target >= 0 && target < pageCount ? target : nil
    }

    private func scheduleEdgeFlip(_ dir: Int) {
        guard edgeDir != dir else { return }
        edgeDir = dir
        edgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let mode = self.drag?.mode else { return }
            switch mode {
            case .main:
                if let target = Self.edgePageTarget(
                    currentPage: self.main.page,
                    direction: dir,
                    pageCount: self.mainPageCount
                ) {
                    self.setPage(target, ctx: .main)
                }
            case .folder:
                if let target = Self.edgePageTarget(
                    currentPage: self.folderPager.page,
                    direction: dir,
                    pageCount: self.pageCount(.folder)
                ) {
                    self.setPage(target, ctx: .folder)
                }
            case .search:
                self.edgeDir = 0
                return
            }
            self.edgeDir = 0
            // Re-arm while the cursor stays at the same edge. Folder drags use
            // only folderPager/folder context and never advance main.page.
            guard self.drag?.mode == mode else { return }
            switch mode {
            case .main:
                self.evaluateMain()
            case .folder:
                self.evaluateFolder(self.folderMetrics((self.drag?.folderBase.count ?? 0) + 1))
            case .search:
                break
            }
        }
        edgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
    }

    private func cancelEdgeFlip() {
        edgeWork?.cancel()
        edgeDir = 0
    }

    private func leaveFolder(_ fid: UUID) {
        guard var d = drag else { return }
        d.basePages = Layout.updateFolder(fid, in: pages) { $0.apps = d.folderBase }
        d.mode = .main
        d.insert = nil
        d.mergeTarget = nil
        pending = .none
        pendingWork?.cancel()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) {
            drag = d
        }
        if openFolderID != nil { closeFolder() }
        synchronizeIconVisibility()
    }

    func endDrag() {
        removeDragMonitor()
        pendingWork?.cancel()
        cancelEdgeFlip()
        guard var d = drag, !d.landing else { return }
        // Reordering uses the actual drop position. Merging still requires dwell.
        switch pending {
        case .reflow(let slot): d.insert = slot
        case .folder(let index): d.folderInsert = index
        case .none, .merge: break
        }
        pending = .none

        let previousPages = pages
        var result: [[Entry]]
        var landingID = d.entry.id
        var target: CGPoint?
        switch d.mode {
        case .folder(let fid):
            guard case .app(let a) = d.entry else { return }
            var apps = d.folderBase
            let i = min(d.folderInsert, apps.count)
            apps.insert(a, at: i)
            result = Layout.updateFolder(fid, in: pages) { $0.apps = apps }
            target = folderIconCenter(index: i, count: apps.count)
        case .main, .search:
            if let t = d.mergeTarget, case .app(let a) = d.entry {
                (result, landingID) = Layout.merge(app: a, into: t, pages: d.basePages, catalog: catalog)
                d.landingScale = 0.3
            } else if d.insert != nil {
                result = mainPages(inserting: d)
            } else {
                result = d.basePages
                let p = min(main.page, result.count)
                if p == result.count { result.append([]) }
                result[p].append(d.entry)
            }
        }
        if case .folder(let ofid) = d.origin { result = Layout.dissolve(folder: ofid, in: result) }
        result = Layout.normalize(Layout.pruneEmptyFolders(result), capacity: capacity, removeEmpty: true)

        guard let generation = dragGeneration,
              session.commitDrag(generation, to: result) else {
            drag = nil
            dragGeneration = nil
            return
        }
        dragGeneration = nil
        if result != previousPages { layoutRecovery.markEdited() }
        d.landing = true
        withAnimation(motionAnimation(.spring(response: 0.3, dampingFraction: 0.86))) {
            pages = result
            clampPages()
            if d.mode == .main, let c = mainIconCenter(of: landingID, in: result) { target = c }
            drag = d
            if let t = target {
                dragLocation = CGPoint(x: t.x + d.grab.width, y: t.y + d.grab.height)
            }
        }
        reconcileFolderPresentation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self, drag?.landing == true else { return }
            drag = nil
            synchronizeIconVisibility()
            finishPendingCatalog()
        }
        scheduleSave()
    }

    private func stopDragTracking() {
        removeDragMonitor()
        pendingWork?.cancel()
        cancelEdgeFlip()
        pending = .none
    }

    func cancelDrag() {
        stopDragTracking()
        let originFolderPage = drag?.originFolderPage
        _ = session.cancelDrag()
        dragGeneration = nil
        if drag != nil { withAnimation(motionAnimation(reflowSpring)) { drag = nil } }
        if let originFolderPage, openFolderID != nil {
            folderPager.reset(to: originFolderPage)
        }
        reconcileFolderPresentation()
        synchronizeIconVisibility()
        finishPendingCatalog()
    }
}
