import Foundation

/// Versioned, revision-ordered layout persistence for MainActor UI callers.
///
/// `update` accepts and coalesces snapshots, while `save` and `flush` wait for
/// durable storage. A single actor-owned writer performs encoding and file I/O
/// on a detached background task; only one write can be in flight at a time.
actor LayoutRepository {
    static let currentSchemaVersion = 2
    static let supportedSchemaVersions = 1...currentSchemaVersion

    struct Snapshot: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let revision: UInt64
        let pages: [[Entry]]
        let updatedAt: Date
        /// Last selected copy for each stable catalog identity. This is path
        /// recovery metadata, never the identity stored in Entry.app.
        let preferredURLs: [String: URL]
        let recovery: LayoutRecovery

        init(
            schemaVersion: Int = LayoutRepository.currentSchemaVersion,
            revision: UInt64,
            pages: [[Entry]],
            updatedAt: Date = Date(),
            preferredURLs: [String: URL] = [:],
            recovery: LayoutRecovery = LayoutRecovery()
        ) {
            self.schemaVersion = schemaVersion
            self.revision = revision
            self.pages = pages
            self.updatedAt = updatedAt
            self.preferredURLs = preferredURLs
            self.recovery = recovery
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, revision, pages, updatedAt, preferredURLs, recovery
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            revision = try container.decode(UInt64.self, forKey: .revision)
            pages = try container.decode([[Entry]].self, forKey: .pages)
            updatedAt = try container.decode(Date.self, forKey: .updatedAt)
            // Schema v1 did not have either field. decodeIfPresent is
            // intentionally explicit so those files migrate without failure.
            preferredURLs = try container.decodeIfPresent([String: URL].self, forKey: .preferredURLs) ?? [:]
            recovery = try container.decodeIfPresent(LayoutRecovery.self, forKey: .recovery) ?? LayoutRecovery()
        }
    }

    enum ReadFailure: Swift.Error, Equatable, Sendable {
        case missing
        case unreadable(String)
        case corrupt(String)
        case unsupportedSchemaVersion(found: Int, supported: Int)
        case invalidRevision(UInt64)
    }

    enum Error: Swift.Error, Equatable, Sendable {
        case closed
        case revisionOverflow
        case unsupportedSchemaVersion(found: Int, supported: Int)
        case unrecoverable(primary: ReadFailure, backup: ReadFailure)
        case encodingFailed(String)
        case createDirectoryFailed(file: URL, message: String)
        case backupFailed(file: URL, message: String)
        case preservationFailed(file: URL, message: String)
        case writeFailed(file: URL, message: String)
    }

    struct LoadResult: Equatable, Sendable {
        enum Source: String, Equatable, Sendable {
            case primary
            case backup
            case legacy
        }

        let snapshot: Snapshot
        let source: Source

        /// Non-nil when a damaged or unreadable primary was left untouched and
        /// the returned snapshot came from the known-good backup.
        let preservedPrimaryURL: URL?
    }

    private struct DiskSnapshot {
        let snapshot: Snapshot
        let data: Data
    }

    private struct SchemaEnvelope: Decodable {
        let schemaVersion: Int?
    }

    /// Relaunch's v1 file had exactly these two keys. It is deliberately not
    /// decoded as a modern Snapshot with default values: migration is explicit.
    private struct LegacySnapshot: Decodable {
        let version: Int
        let pages: [[Entry]]

        enum CodingKeys: String, CodingKey { case version, pages }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard Set(container.allKeys) == Set([.version, .pages]) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Not a LayoutStore v1 pages/version file"
                ))
            }
            version = try container.decode(Int.self, forKey: .version)
            guard version == 1 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .version,
                    in: container,
                    debugDescription: "Unsupported LayoutStore version"
                )
            }
            pages = try container.decode([[Entry]].self, forKey: .pages)
        }
    }

    private let directory: URL
    private let primaryURL: URL
    private let backupURL: URL

    private var highestRevision: UInt64 = 0
    private var latestSnapshot: Snapshot?
    private var pendingSnapshot: Snapshot?
    private var writer: Task<Error?, Never>?
    private var acceptsUpdates = true

    /// Uses Application Support/MyRelaunch by default. Tests inject an isolated
    /// directory, so constructing a repository never touches the real location.
    init(directory: URL? = nil) {
        let resolvedDirectory = directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0].appendingPathComponent("MyRelaunch", isDirectory: true)

        self.directory = resolvedDirectory
        self.primaryURL = resolvedDirectory.appendingPathComponent("layout.json")
        self.backupURL = resolvedDirectory.appendingPathComponent("layout.backup.json")
    }

    var primaryFileURL: URL { primaryURL }
    var backupFileURL: URL { backupURL }

    /// Loads and validates the newest usable snapshot.
    ///
    /// A backup recovery is intentionally in memory only: a malformed primary
    /// remains byte-for-byte untouched. A later successful save preserves a copy
    /// before replacing it. If neither file is usable, `.unrecoverable` reports
    /// both deterministic failure values and no file is removed or modified.
    func load() async throws -> LoadResult? {
        _ = try await waitForHighestRevision()

        let primary = Self.readDiskSnapshot(from: primaryURL)
        switch primary {
        case .success(let disk):
            adopt(disk.snapshot)
            return LoadResult(snapshot: disk.snapshot, source: .primary, preservedPrimaryURL: nil)

        case .failure(let primaryFailure):
            if case .unsupportedSchemaVersion(let found, let supported) = primaryFailure {
                throw Error.unsupportedSchemaVersion(found: found, supported: supported)
            }
            if case .corrupt = primaryFailure,
               let legacy = Self.readLegacyDiskSnapshot(from: primaryURL) {
                adopt(legacy.snapshot)
                return LoadResult(
                    snapshot: legacy.snapshot,
                    source: .legacy,
                    preservedPrimaryURL: primaryURL
                )
            }

            switch Self.readDiskSnapshot(from: backupURL) {
            case .success(let backup):
                adopt(backup.snapshot)
                let preservedURL: URL?
                if case .missing = primaryFailure {
                    preservedURL = nil
                } else {
                    preservedURL = primaryURL
                }
                return LoadResult(
                    snapshot: backup.snapshot,
                    source: .backup,
                    preservedPrimaryURL: preservedURL
                )

            case .failure(let backupFailure):
                if case .missing = primaryFailure, case .missing = backupFailure {
                    return nil
                }
                throw Error.unrecoverable(primary: primaryFailure, backup: backupFailure)
            }
        }
    }

    /// Creates a monotonically increasing snapshot and schedules its write.
    /// The returned snapshot is not necessarily durable yet; use `flush` when
    /// durability is required. Full-page snapshots allow intermediate revisions
    /// to be coalesced without losing the newest state.
    @discardableResult
    func update(
        _ pages: [[Entry]],
        preferredURLs: [String: URL] = [:],
        recovery: LayoutRecovery = LayoutRecovery()
    ) throws -> Snapshot {
        try enqueue(pages, preferredURLs: preferredURLs, recovery: recovery)
    }

    /// Schedules a snapshot and waits until the highest submitted revision is
    /// durable. The returned value is the newest durable snapshot; it can be
    /// newer than this call's submission if another update arrived meanwhile.
    @discardableResult
    func save(
        _ pages: [[Entry]],
        preferredURLs: [String: URL] = [:],
        recovery: LayoutRecovery = LayoutRecovery()
    ) async throws -> Snapshot {
        let submitted = try enqueue(pages, preferredURLs: preferredURLs, recovery: recovery)
        return try await waitForHighestRevision() ?? submitted
    }

    /// Waits for in-flight work and writes the highest pending revision. If a
    /// previous write failed, the retained pending snapshot is retried.
    @discardableResult
    func flush() async throws -> Snapshot? {
        try await waitForHighestRevision()
    }

    /// Normal termination/update barrier: rejects new edits, waits for in-flight
    /// writes, and commits the highest revision. It is idempotent. After failure,
    /// call `finish` or `flush` again to retry the retained snapshot.
    @discardableResult
    func finish() async throws -> Snapshot? {
        acceptsUpdates = false
        do {
            return try await waitForHighestRevision()
        } catch {
            // A canceled quit may be followed by more edits or a retry. A
            // successful finish remains closed; only the failed barrier reopens.
            acceptsUpdates = true
            throw error
        }
    }

    private func enqueue(
        _ pages: [[Entry]],
        preferredURLs: [String: URL],
        recovery: LayoutRecovery
    ) throws -> Snapshot {
        guard acceptsUpdates else { throw Error.closed }
        guard highestRevision < UInt64.max else { throw Error.revisionOverflow }

        let revision = highestRevision + 1
        highestRevision = revision
        let snapshot = Snapshot(
            revision: revision,
            pages: pages,
            preferredURLs: preferredURLs,
            recovery: recovery
        )
        latestSnapshot = snapshot
        pendingSnapshot = snapshot
        startWriterIfNeeded()
        return snapshot
    }

    private func adopt(_ snapshot: Snapshot) {
        highestRevision = max(highestRevision, snapshot.revision)
        if latestSnapshot == nil || snapshot.revision > latestSnapshot!.revision {
            latestSnapshot = snapshot
        }
    }

    private func startWriterIfNeeded() {
        guard writer == nil, pendingSnapshot != nil else { return }
        writer = Task { [self] in
            await drainWrites()
        }
    }

    /// Runs on the actor, but each encode/write operation is detached. Awaiting
    /// that operation makes the actor reentrant for state updates, never for a
    /// second writer: `writer` remains non-nil until the queue reaches a boundary.
    private func drainWrites() async -> Error? {
        while let snapshot = pendingSnapshot {
            pendingSnapshot = nil

            let directory = self.directory
            let primaryURL = self.primaryURL
            let backupURL = self.backupURL
            let result = await Task.detached(priority: .utility) {
                Self.persist(
                    snapshot,
                    directory: directory,
                    primaryURL: primaryURL,
                    backupURL: backupURL
                )
            }.value

            switch result {
            case .success(let durable):
                adopt(durable)
                // Another process may already have written a newer revision.
                // Such a revision makes any older pending snapshot redundant.
                if let pending = pendingSnapshot, pending.revision <= durable.revision {
                    pendingSnapshot = nil
                }

            case .failure(let error):
                if pendingSnapshot == nil {
                    // Keep the complete failed snapshot for an explicit flush or
                    // finish retry. No original file is removed on this path.
                    pendingSnapshot = snapshot
                    writer = nil
                    return error
                }
                // A newer complete snapshot superseded the failed one. Continue
                // immediately so an old failure does not block the newest state.
            }
        }

        writer = nil
        return nil
    }

    private func waitForHighestRevision() async throws -> Snapshot? {
        while true {
            if let writer {
                if let error = await writer.value {
                    throw error
                }
                // Updates may have arrived while the completed writer awaited.
                // Re-read actor state until no writer or pending snapshot remains.
                continue
            }

            if pendingSnapshot != nil {
                startWriterIfNeeded()
                continue
            }

            return latestSnapshot
        }
    }

    private static func persist(
        _ snapshot: Snapshot,
        directory: URL,
        primaryURL: URL,
        backupURL: URL
    ) -> Result<Snapshot, Error> {
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            data = try encoder.encode(snapshot)
        } catch {
            return .failure(.encodingFailed(String(describing: error)))
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure(.createDirectoryFailed(
                file: directory,
                message: String(describing: error)
            ))
        }

        var knownGoodPrimary: Data?
        switch readDiskSnapshot(from: primaryURL) {
        case .success(let existing):
            // This disk check is the final guard against an old actor/request
            // replacing a newer or equal revision written by someone else.
            if existing.snapshot.revision >= snapshot.revision {
                return .success(existing.snapshot)
            }
            knownGoodPrimary = existing.data

        case .failure(.missing):
            break

        case .failure(.unsupportedSchemaVersion(let found, let supported)):
            // Do not replace data written by a newer schema.
            return .failure(.unsupportedSchemaVersion(found: found, supported: supported))

        case .failure:
            // A corrupt or legacy primary is never used as a known-good backup.
            // Preserve its bytes before the first successful replacement; if this
            // copy fails, abort without touching the original primary.
            let legacy = readLegacyDiskSnapshot(from: primaryURL)
            let preservedURL = directory.appendingPathComponent(
                legacy == nil
                    ? "layout.corrupt-\(UUID().uuidString).json"
                    : "layout.legacy-v1-\(UUID().uuidString).json"
            )
            do {
                try FileManager.default.copyItem(at: primaryURL, to: preservedURL)
            } catch {
                return .failure(.preservationFailed(
                    file: primaryURL,
                    message: String(describing: error)
                ))
            }
        }

        if let knownGoodPrimary {
            do {
                // Validate-then-copy: only a decodable, supported primary can
                // replace the previous known-good backup.
                try knownGoodPrimary.write(to: backupURL, options: .atomic)
            } catch {
                return .failure(.backupFailed(
                    file: backupURL,
                    message: String(describing: error)
                ))
            }
        }

        do {
            // Foundation's atomic option writes a same-directory temporary file
            // and renames it, leaving the old primary in place on write failure.
            try data.write(to: primaryURL, options: .atomic)
            return .success(snapshot)
        } catch {
            return .failure(.writeFailed(
                file: primaryURL,
                message: String(describing: error)
            ))
        }
    }

    private static func readLegacyDiskSnapshot(from url: URL) -> DiskSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: data)
        else { return nil }
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let snapshot = Snapshot(
            revision: 1,
            pages: legacy.pages,
            updatedAt: modified?.contentModificationDate ?? Date()
        )
        return DiskSnapshot(snapshot: snapshot, data: data)
    }

    private static func readDiskSnapshot(from url: URL) -> Result<DiskSnapshot, ReadFailure> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(.missing)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .failure(.unreadable(String(describing: error)))
        }

        let decoder = JSONDecoder()
        do {
            let snapshot = try decoder.decode(Snapshot.self, from: data)
            guard supportedSchemaVersions.contains(snapshot.schemaVersion) else {
                return .failure(.unsupportedSchemaVersion(
                    found: snapshot.schemaVersion,
                    supported: currentSchemaVersion
                ))
            }
            guard snapshot.revision > 0 else {
                return .failure(.invalidRevision(snapshot.revision))
            }
            return .success(DiskSnapshot(snapshot: snapshot, data: data))
        } catch {
            // A future schema may have an incompatible pages shape. Inspect its
            // version before classifying the whole file as generic corruption.
            if let envelope = try? decoder.decode(SchemaEnvelope.self, from: data),
               let version = envelope.schemaVersion,
               !supportedSchemaVersions.contains(version) {
                return .failure(.unsupportedSchemaVersion(
                    found: version,
                    supported: currentSchemaVersion
                ))
            }
            return .failure(.corrupt(String(describing: error)))
        }
    }
}
