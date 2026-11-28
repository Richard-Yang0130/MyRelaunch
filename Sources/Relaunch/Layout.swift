import Foundation

/// A folder groups apps on the grid. Apps are stored flat; paging inside the
/// folder is derived from the folder panel's capacity.
struct Folder: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var apps: [String]
}

/// One slot on a page: either an app (by catalog id) or a folder.
enum Entry: Hashable, Identifiable, Sendable {
    case app(String)
    case folder(Folder)

    var id: String {
        switch self {
        case .app(let a): return "app:" + a
        case .folder(let f): return "folder:" + f.id.uuidString
        }
    }

    var isApp: Bool {
        if case .app = self { return true }
        return false
    }
}

extension Entry: Codable {
    private enum Key: String, CodingKey { case app, folder }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        if let a = try c.decodeIfPresent(String.self, forKey: .app) {
            self = .app(a)
        } else {
            self = .folder(try c.decode(Folder.self, forKey: .folder))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .app(let a): try c.encode(a, forKey: .app)
        case .folder(let f): try c.encode(f, forKey: .folder)
        }
    }
}

/// Recovery information for applications which are temporarily absent from a
/// successful catalog scan. Entry identity remains the catalog/bundle identity;
/// URLs are persisted separately by LayoutRepository.
struct LayoutRecovery: Codable, Equatable, Sendable {
    enum Container: Codable, Equatable, Sendable {
        case main(page: Int)
        case folder(UUID)
    }

    struct Application: Codable, Equatable, Sendable {
        let container: Container
        let index: Int
        /// Entry.id on the main grid, or an application ID inside a folder.
        let successorID: String?
        let ordinal: Int
        let layoutRevision: UInt64
    }

    var applications: [String: Application] = [:]
    /// Advances only for user layout edits, not for directory reconciliation.
    /// A missing app can therefore distinguish an untouched layout from one
    /// which was reorganized while it was unavailable.
    var layoutRevision: UInt64 = 0

    init(
        applications: [String: Application] = [:],
        layoutRevision: UInt64 = 0
    ) {
        self.applications = applications
        self.layoutRevision = layoutRevision
    }

    mutating func markEdited() {
        layoutRevision &+= 1
    }
}

/// Pure functions over `[[Entry]]` (pages of entries).
enum Layout {
    struct Reconciliation: Equatable, Sendable {
        let pages: [[Entry]]
        let recovery: LayoutRecovery
    }

    /// Cascades overflow onto following pages, iOS/Launchpad style.
    static func normalize(_ pages: [[Entry]], capacity: Int, removeEmpty: Bool) -> [[Entry]] {
        var out = pages
        var i = 0
        while i < out.count {
            if out[i].count > capacity {
                let overflow = Array(out[i][capacity...])
                out[i].removeSubrange(capacity...)
                if i + 1 == out.count { out.append([]) }
                out[i + 1].insert(contentsOf: overflow, at: 0)
            }
            i += 1
        }
        if removeEmpty { out.removeAll { $0.isEmpty } }
        return out.isEmpty ? [[]] : out
    }

    static func locate(_ id: String, in pages: [[Entry]]) -> (page: Int, index: Int)? {
        for (p, page) in pages.enumerated() {
            if let i = page.firstIndex(where: { $0.id == id }) { return (p, i) }
        }
        return nil
    }

    static func folder(_ id: UUID, in pages: [[Entry]]) -> Folder? {
        for page in pages {
            for e in page { if case .folder(let f) = e, f.id == id { return f } }
        }
        return nil
    }

    static func updateFolder(_ id: UUID, in pages: [[Entry]], _ change: (inout Folder) -> Void) -> [[Entry]] {
        pages.map { page in
            page.map { e in
                guard case .folder(var f) = e, f.id == id else { return e }
                change(&f)
                return .folder(f)
            }
        }
    }

    /// Compatibility wrapper for callers which only need the visible pages.
    static func reconcile(_ pages: [[Entry]], catalog: [String: AppInfo], capacity: Int) -> [[Entry]] {
        reconcileWithRecovery(pages, catalog: catalog, capacity: capacity).pages
    }

    /// Removes temporarily absent apps without consuming visible slots and
    /// retains enough stable identity/order information to restore them later.
    /// A failed scan never reaches this function.
    static func reconcileWithRecovery(
        _ pages: [[Entry]],
        catalog: [String: AppInfo],
        capacity: Int,
        recovery existingRecovery: LayoutRecovery = LayoutRecovery()
    ) -> Reconciliation {
        var recovery = existingRecovery
        var seen = Set<String>()
        var ordinal = 0
        let flattened = pages.flatMap { $0 }
        var flattenedIndex = 0

        var out: [[Entry]] = pages.enumerated().map { pageIndex, page in
            page.enumerated().compactMap { entryIndex, entry -> Entry? in
                defer { flattenedIndex += 1 }
                switch entry {
                case .app(let id):
                    let originalOrdinal = ordinal
                    ordinal += 1
                    guard catalog[id] != nil else {
                        if recovery.applications[id] == nil {
                            recovery.applications[id] = LayoutRecovery.Application(
                                container: .main(page: pageIndex),
                                index: entryIndex,
                                successorID: flattenedIndex + 1 < flattened.count
                                    ? flattened[flattenedIndex + 1].id : nil,
                                ordinal: originalOrdinal,
                                layoutRevision: recovery.layoutRevision
                            )
                        }
                        return nil
                    }
                    guard seen.insert(id).inserted else { return nil }
                    recovery.applications.removeValue(forKey: id)
                    return entry

                case .folder(var folder):
                    let folderID = folder.id
                    let originalApps = folder.apps
                    folder.apps = originalApps.enumerated().compactMap { index, id in
                        let originalOrdinal = ordinal
                        ordinal += 1
                        guard catalog[id] != nil else {
                            if recovery.applications[id] == nil {
                                recovery.applications[id] = LayoutRecovery.Application(
                                    container: .folder(folderID),
                                    index: index,
                                    successorID: index + 1 < originalApps.count
                                        ? originalApps[index + 1] : nil,
                                    ordinal: originalOrdinal,
                                    layoutRevision: recovery.layoutRevision
                                )
                            }
                            return nil
                        }
                        guard seen.insert(id).inserted else { return nil }
                        recovery.applications.removeValue(forKey: id)
                        return id
                    }
                    return folder.apps.isEmpty ? nil : .folder(folder)
                }
            }
        }

        // Dictionary order must not affect restoration. Original app order is
        // stable across scans; bundle identity is a deterministic tie-breaker.
        let restored = recovery.applications
            .filter { catalog[$0.key] != nil && !seen.contains($0.key) }
            .sorted {
                if $0.value.ordinal != $1.value.ordinal {
                    return $0.value.ordinal < $1.value.ordinal
                }
                return $0.key < $1.key
            }
        for (id, metadata) in restored {
            restore(
                id,
                metadata: metadata,
                pages: &out,
                unchanged: metadata.layoutRevision == recovery.layoutRevision
            )
            seen.insert(id)
            recovery.applications.removeValue(forKey: id)
        }

        let missing = catalog.values
            .filter { !seen.contains($0.id) }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        if !missing.isEmpty {
            if out.isEmpty { out = [[]] }
            out[out.count - 1].append(contentsOf: missing.map { .app($0.id) })
        }
        return Reconciliation(
            pages: normalize(out, capacity: capacity, removeEmpty: true),
            recovery: recovery
        )
    }

    private static func restore(
        _ id: String,
        metadata: LayoutRecovery.Application,
        pages: inout [[Entry]],
        unchanged: Bool
    ) {
        if pages.isEmpty { pages = [[]] }
        let app = Entry.app(id)

        switch metadata.container {
        case .main(let originalPage):
            if unchanged, pages.indices.contains(originalPage),
               metadata.index >= 0, metadata.index <= pages[originalPage].count {
                pages[originalPage].insert(app, at: metadata.index)
                return
            }
            if let successor = metadata.successorID,
               let location = locate(successor, in: pages) {
                pages[location.page].insert(app, at: location.index)
                return
            }
            let page = pages.indices.contains(originalPage) ? originalPage : pages.count - 1
            pages[page].append(app)

        case .folder(let folderID):
            let entryID = Entry.folder(Folder(id: folderID, name: "", apps: [])).id
            guard let location = locate(entryID, in: pages),
                  case .folder(var folder) = pages[location.page][location.index]
            else {
                pages[pages.count - 1].append(app)
                return
            }
            if unchanged, metadata.index >= 0, metadata.index <= folder.apps.count {
                folder.apps.insert(id, at: metadata.index)
            } else if let successor = metadata.successorID,
                      let index = folder.apps.firstIndex(of: successor) {
                folder.apps.insert(id, at: index)
            } else {
                folder.apps.append(id)
            }
            pages[location.page][location.index] = .folder(folder)
        }
    }

    /// Drops `app` onto the entry `target`: joins a folder or creates one.
    /// Returns the new pages and the id of the entry the app landed in.
    static func merge(app: String, into target: String, pages: [[Entry]], catalog: [String: AppInfo]) -> ([[Entry]], String) {
        var pages = pages
        guard let loc = locate(target, in: pages) else {
            if pages.isEmpty { pages = [[]] }
            pages[pages.count - 1].append(.app(app))
            return (pages, Entry.app(app).id)
        }
        let result: Entry
        switch pages[loc.page][loc.index] {
        case .folder(var f):
            f.apps.append(app)
            result = .folder(f)
        case .app(let other):
            result = .folder(Folder(name: suggestedName(for: [other, app], catalog: catalog), apps: [other, app]))
        }
        pages[loc.page][loc.index] = result
        return (pages, result.id)
    }

    /// After an app is dragged out of a folder, a folder left with one app
    /// turns back into that app; an empty folder disappears.
    static func dissolve(folder id: UUID, in pages: [[Entry]]) -> [[Entry]] {
        pages.map { page in
            page.compactMap { e -> Entry? in
                guard case .folder(let f) = e, f.id == id else { return e }
                if f.apps.isEmpty { return nil }
                if f.apps.count == 1 { return .app(f.apps[0]) }
                return e
            }
        }
    }

    static func pruneEmptyFolders(_ pages: [[Entry]]) -> [[Entry]] {
        pages.map { page in
            page.filter { if case .folder(let f) = $0 { return !f.apps.isEmpty }; return true }
        }
    }

    static func suggestedName(for apps: [String], catalog: [String: AppInfo]) -> String {
        let cats = apps.compactMap { catalog[$0]?.category }
        if let first = cats.first, cats.allSatisfy({ $0 == first }) { return first }
        return cats.first ?? "Untitled"
    }

    // MARK: Default layout (no saved layout and no Launchpad database)

    /// Apple's apps first in Launchpad's familiar order, remaining Apple apps
    /// alphabetically, Utilities in an "Other" folder, then everything else.
    static let appleOrder = [
        "com.apple.AppStore", "com.apple.Safari", "com.apple.mail", "com.apple.AddressBook",
        "com.apple.iCal", "com.apple.reminders", "com.apple.Notes", "com.apple.FaceTime",
        "com.apple.MobileSMS", "com.apple.Maps", "com.apple.findmy", "com.apple.PhotoBooth",
        "com.apple.Photos", "com.apple.Preview", "com.apple.Music", "com.apple.podcasts",
        "com.apple.TV", "com.apple.VoiceMemos", "com.apple.iBooksX", "com.apple.news",
        "com.apple.stocks", "com.apple.Home", "com.apple.weather", "com.apple.clock",
        "com.apple.freeform", "com.apple.journal", "com.apple.Passwords", "com.apple.games",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote",
        "com.apple.iMovieApp", "com.apple.garageband10", "com.apple.shortcuts",
        "com.apple.Siri", "com.apple.systempreferences",
    ]

    static func defaultLayout(_ apps: [AppInfo], capacity: Int) -> [[Entry]] {
        let byID = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var used = Set<String>()
        var entries: [Entry] = []

        for id in appleOrder {
            guard let a = byID[id], !a.isUtility else { continue }
            entries.append(.app(id)); used.insert(id)
        }
        for a in sorted where a.isApple && !a.isUtility && !used.contains(a.id) {
            entries.append(.app(a.id)); used.insert(a.id)
        }
        let utilities = sorted.filter { $0.isUtility && !used.contains($0.id) }
        if !utilities.isEmpty {
            entries.append(.folder(Folder(name: "Other", apps: utilities.map(\.id))))
            used.formUnion(utilities.map(\.id))
        }
        for a in sorted where !used.contains(a.id) { entries.append(.app(a.id)) }

        return normalize([entries], capacity: capacity, removeEmpty: true)
    }
}

/// Location compatibility only. All reads, migration and writes belong to
/// LayoutRepository; no silent LayoutStore load/save path remains.
enum LayoutStore {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MyRelaunch", isDirectory: true)
    }
}
