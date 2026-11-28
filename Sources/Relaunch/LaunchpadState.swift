import Foundation
import Observation

enum LauncherVisibility: Equatable {
    case hidden
    case presenting
    case visible
    case dismissing
}

/// A monotonically increasing, domain-specific permission to publish a result.
struct Generation: Hashable {
    enum Domain: CaseIterable, Hashable {
        case opening
        case scanning
        case searching
        case wallpaper
        case dragging
    }

    let domain: Domain
    let rawValue: UInt64

    fileprivate init(domain: Domain, rawValue: UInt64) {
        self.domain = domain
        self.rawValue = rawValue
    }
}

/// The source snapshot is retained independently of any source view's lifetime.
struct DragSession<Source> {
    let generation: Generation
    let source: Source
}

enum LaunchpadEscapeAction: Equatable {
    case cancelDrag
    case closeFolder(UUID)
    case clearSearch
    case exitOrganizing
    case closeLauncher(Generation)
    case none
}

/// Session coordination only. Search ranking, paging geometry and drag candidate
/// evaluation remain in their respective domain types.
@Observable
@MainActor
final class LaunchpadState<StableLayout> {
    private(set) var visibility: LauncherVisibility = .hidden
    private(set) var stableLayout: StableLayout
    private(set) var currentPage: Int

    private(set) var query = ""
    private(set) var queryRevision: UInt64 = 0
    private(set) var searchSelection: Int?
    private(set) var openFolderID: UUID?
    private(set) var isOrganizing = false
    private(set) var dragSession: DragSession<StableLayout>?

    /// The requested destination, rather than the possibly interrupted animation.
    private var wantsToBeVisible = false
    private var generations: [Generation.Domain: Generation] = [:]

    init(stableLayout: StableLayout, page: Int = 0) {
        self.stableLayout = stableLayout
        self.currentPage = max(0, page)
        for domain in Generation.Domain.allCases {
            generations[domain] = Generation(domain: domain, rawValue: 0)
        }
    }

    // MARK: Visibility

    /// Starts or reverses into presentation. The returned token must gate the
    /// animation completion; an explicit request does not toggle a visible panel.
    @discardableResult
    func present() -> Generation {
        wantsToBeVisible = true
        visibility = .presenting
        return advance(.opening)
    }

    /// Cancel work at dismissal while retaining the content being faded out.
    @discardableResult
    func dismiss() -> Generation {
        wantsToBeVisible = false
        visibility = .dismissing
        let generation = advance(.opening)
        if cancelDrag() == nil { _ = advance(.dragging) }
        _ = advance(.searching)
        _ = advance(.wallpaper)
        return generation
    }

    /// Dock, hotkey and gesture entry points use the latest requested destination,
    /// so rapid toggles converge even while an animation is in flight.
    @discardableResult
    func toggle() -> Generation {
        wantsToBeVisible ? dismiss() : present()
    }

    @discardableResult
    func completePresentation(_ generation: Generation) -> Bool {
        guard wantsToBeVisible, visibility == .presenting else { return false }
        return commit(generation) { visibility = .visible }
    }

    @discardableResult
    func completeDismissal(_ generation: Generation) -> Bool {
        guard !wantsToBeVisible, visibility == .dismissing else { return false }
        return commit(generation) {
            visibility = .hidden
            clearTemporaryState()
        }
    }

    // MARK: Generation-gated publication

    func beginScan() -> Generation {
        advance(.scanning)
    }

    func beginWallpaper() -> Generation {
        advance(.wallpaper)
    }

    var currentOpeningGeneration: Generation {
        generations[.opening]!
    }

    func isCurrent(_ generation: Generation) -> Bool {
        generations[generation.domain] == generation
    }

    /// Runs `update` only for the newest token in that token's domain. Cancellation
    /// remains useful for saving work, but is not relied upon for ordering.
    @discardableResult
    func commit(_ generation: Generation, _ update: () -> Void) -> Bool {
        guard isCurrent(generation) else { return false }
        update()
        return true
    }

    // MARK: Search and temporary session state

    /// Equal text is a no-op and returns the current search token. A real query
    /// change advances both the revision used by the UI and the async generation.
    @discardableResult
    func setQuery(_ newValue: String) -> Generation {
        guard newValue != query else { return generations[.searching]! }
        query = newValue
        queryRevision += 1
        searchSelection = nil
        return advance(.searching)
    }

    /// Both checks are required: a result must belong to the latest query text and
    /// to the newest async search request for that text.
    @discardableResult
    func commitSearch(_ generation: Generation, queryRevision revision: UInt64, _ update: () -> Void) -> Bool {
        guard generation.domain == .searching, revision == queryRevision else { return false }
        return commit(generation, update)
    }

    func setSearchSelection(_ selection: Int?) {
        searchSelection = query.isEmpty ? nil : selection
    }

    func setPage(_ page: Int) {
        currentPage = max(0, page)
    }

    /// Publishes a stable synchronous layout change. Animated drag previews should
    /// stay outside this value and use the session source as their restoration base.
    func setStableLayout(_ layout: StableLayout) {
        stableLayout = layout
    }

    func openFolder(_ id: UUID) {
        openFolderID = id
    }

    @discardableResult
    func closeFolder() -> UUID? {
        let id = openFolderID
        openFolderID = nil
        return id
    }

    func setOrganizing(_ organizing: Bool) {
        isOrganizing = organizing
    }

    // MARK: Drag session skeleton

    /// Starting a newer session supersedes the old token while retaining the
    /// original restoration source until a drop is committed.
    @discardableResult
    func beginDrag() -> Generation {
        let source = dragSession?.source ?? stableLayout
        let generation = advance(.dragging)
        dragSession = DragSession(generation: generation, source: source)
        return generation
    }

    /// Commits one drop and retires its token, so duplicate or late drop callbacks
    /// cannot publish the same session again.
    @discardableResult
    func commitDrag(_ generation: Generation, to layout: StableLayout) -> Bool {
        guard dragSession?.generation == generation else { return false }
        return commit(generation) {
            stableLayout = layout
            dragSession = nil
            _ = advance(.dragging)
        }
    }

    /// Restores the value captured at pickup and invalidates all pending callbacks.
    @discardableResult
    func cancelDrag() -> StableLayout? {
        guard let session = dragSession else { return nil }
        stableLayout = session.source
        dragSession = nil
        _ = advance(.dragging)
        return session.source
    }

    // MARK: Escape priority

    @discardableResult
    func handleEscape() -> LaunchpadEscapeAction {
        guard visibility != .hidden, visibility != .dismissing else { return .none }
        if dragSession != nil {
            _ = cancelDrag()
            return .cancelDrag
        }
        if let id = closeFolder() {
            return .closeFolder(id)
        }
        if !query.isEmpty {
            _ = setQuery("")
            return .clearSearch
        }
        if isOrganizing {
            isOrganizing = false
            return .exitOrganizing
        }
        return .closeLauncher(dismiss())
    }

    private func clearTemporaryState() {
        _ = closeFolder()
        isOrganizing = false
        if !query.isEmpty {
            query = ""
            queryRevision += 1
        }
        searchSelection = nil
    }

    private func advance(_ domain: Generation.Domain) -> Generation {
        let next = Generation(domain: domain, rawValue: (generations[domain]?.rawValue ?? 0) + 1)
        generations[domain] = next
        return next
    }
}
