import XCTest
@testable import MyRelaunch

final class LayoutRepositoryTests: XCTestCase {
    private var directory: URL!

    private var primaryURL: URL { directory.appendingPathComponent("layout.json") }
    private var backupURL: URL { directory.appendingPathComponent("layout.backup.json") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LayoutRepositoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
        try super.tearDownWithError()
    }

    func testSaveAndLoadRoundTripPagesAndMetadata() async throws {
        let repository = LayoutRepository(directory: directory)
        let folder = Folder(name: "Utilities", apps: ["com.apple.calculator"])
        let pages = [[Entry.app("com.apple.Safari"), .folder(folder)]]

        let saved = try await repository.save(pages)
        XCTAssertEqual(saved.schemaVersion, LayoutRepository.currentSchemaVersion)
        XCTAssertEqual(saved.revision, 1)
        XCTAssertEqual(saved.pages, pages)

        let reader = LayoutRepository(directory: directory)
        let result = try await requireLoad(reader)
        XCTAssertEqual(result.source, .primary)
        XCTAssertNil(result.preservedPrimaryURL)
        XCTAssertEqual(result.snapshot.schemaVersion, saved.schemaVersion)
        XCTAssertEqual(result.snapshot.revision, saved.revision)
        XCTAssertEqual(result.snapshot.pages, pages)
        XCTAssertEqual(
            result.snapshot.updatedAt.timeIntervalSince1970,
            saved.updatedAt.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: primaryURL.path))
    }

    func testRevisionIsMonotonicAcrossSavesAndRepositoryInstances() async throws {
        let repository = LayoutRepository(directory: directory)
        let first = try await repository.save([[.app("a")]])
        let second = try await repository.save([[.app("b")]])
        XCTAssertLessThan(first.revision, second.revision)

        let reader = LayoutRepository(directory: directory)
        let loaded = try await requireLoad(reader)
        XCTAssertEqual(loaded.snapshot.revision, second.revision)

        let third = try await reader.save([[.app("c")]])
        XCTAssertEqual(third.revision, second.revision + 1)
        let disk = try JSONDecoder().decode(
            LayoutRepository.Snapshot.self,
            from: Data(contentsOf: primaryURL)
        )
        XCTAssertEqual(disk.revision, third.revision)
        XCTAssertEqual(disk.pages, [[.app("c")]])
    }

    func testOlderRevisionCannotOverwriteNewerPrimary() async throws {
        let newest = LayoutRepository.Snapshot(revision: 40, pages: [[.app("newest")]])
        let originalData = try writeSnapshot(newest, to: primaryURL)
        let repository = LayoutRepository(directory: directory)

        let result = try await repository.save([[.app("stale")]])
        XCTAssertEqual(result.revision, newest.revision)
        XCTAssertEqual(result.pages, newest.pages)
        XCTAssertEqual(try Data(contentsOf: primaryURL), originalData)

        let next = try await repository.save([[.app("next")]])
        XCTAssertEqual(next.revision, newest.revision + 1)
    }

    func testCorruptPrimaryRecoversBackupAndPreservesBothFiles() async throws {
        let repository = LayoutRepository(directory: directory)
        _ = try await repository.save([[.app("known-good")]])
        _ = try await repository.save([[.app("current")]])
        let backupBefore = try Data(contentsOf: backupURL)

        let corruptData = Data("not-json-primary".utf8)
        try corruptData.write(to: primaryURL)
        let reader = LayoutRepository(directory: directory)

        let result = try await requireLoad(reader)
        XCTAssertEqual(result.source, .backup)
        XCTAssertEqual(result.preservedPrimaryURL, primaryURL)
        XCTAssertEqual(result.snapshot.revision, 1)
        XCTAssertEqual(result.snapshot.pages, [[.app("known-good")]])
        XCTAssertEqual(try Data(contentsOf: primaryURL), corruptData)
        XCTAssertEqual(try Data(contentsOf: backupURL), backupBefore)
    }

    func testMissingBackupReturnsDeterministicErrorAndKeepsCorruptPrimary() async throws {
        let repository = LayoutRepository(directory: directory)
        _ = try await repository.save([[.app("a")]])
        let corruptData = Data("broken-primary".utf8)
        try corruptData.write(to: primaryURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))

        let reader = LayoutRepository(directory: directory)
        do {
            _ = try await reader.load()
            XCTFail("Expected an unrecoverable error")
        } catch let error as LayoutRepository.Error {
            guard case .unrecoverable(let primaryFailure, let backupFailure) = error else {
                return XCTFail("Unexpected repository error: \(error)")
            }
            guard case .corrupt = primaryFailure else {
                return XCTFail("Expected primary corruption, got \(primaryFailure)")
            }
            XCTAssertEqual(backupFailure, .missing)
        }

        XCTAssertEqual(try Data(contentsOf: primaryURL), corruptData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))
    }

    func testCorruptPrimaryAndBackupReturnDeterministicErrorWithoutDeletingEither() async throws {
        let repository = LayoutRepository(directory: directory)
        _ = try await repository.save([[.app("one")]])
        _ = try await repository.save([[.app("two")]])

        let corruptPrimary = Data("broken-primary".utf8)
        let corruptBackup = Data("broken-backup".utf8)
        try corruptPrimary.write(to: primaryURL)
        try corruptBackup.write(to: backupURL)
        let reader = LayoutRepository(directory: directory)

        do {
            _ = try await reader.load()
            XCTFail("Expected an unrecoverable error")
        } catch let error as LayoutRepository.Error {
            guard case .unrecoverable(let primaryFailure, let backupFailure) = error else {
                return XCTFail("Unexpected repository error: \(error)")
            }
            guard case .corrupt = primaryFailure, case .corrupt = backupFailure else {
                return XCTFail("Expected both files to be corrupt: \(primaryFailure), \(backupFailure)")
            }
        }

        XCTAssertEqual(try Data(contentsOf: primaryURL), corruptPrimary)
        XCTAssertEqual(try Data(contentsOf: backupURL), corruptBackup)
    }

    func testUnsupportedSchemaVersionIsExplicitAndLeavesPrimaryUntouched() async throws {
        let repository = LayoutRepository(directory: directory)
        let saved = try await repository.save([[.app("current")]])
        let future = LayoutRepository.Snapshot(
            schemaVersion: LayoutRepository.currentSchemaVersion + 1,
            revision: saved.revision + 1,
            pages: [[.app("future")]]
        )
        let futureData = try writeSnapshot(future, to: primaryURL)
        let reader = LayoutRepository(directory: directory)

        do {
            _ = try await reader.load()
            XCTFail("Expected an unsupported schema error")
        } catch LayoutRepository.Error.unsupportedSchemaVersion(let found, let supported) {
            XCTAssertEqual(found, LayoutRepository.currentSchemaVersion + 1)
            XCTAssertEqual(supported, LayoutRepository.currentSchemaVersion)
        }

        XCTAssertEqual(try Data(contentsOf: primaryURL), futureData)
    }

    func testFlushWritesHighestRevisionAndFinishClosesUpdates() async throws {
        let repository = LayoutRepository(directory: directory)
        let first = try await repository.update([[.app("old")]])
        let highest = try await repository.update([[.app("new")]])
        XCTAssertEqual(highest.revision, first.revision + 1)

        let flushResult = try await repository.flush()
        let flushed = try XCTUnwrap(flushResult)
        XCTAssertEqual(flushed.revision, highest.revision)
        XCTAssertEqual(flushed.pages, highest.pages)

        let reader = LayoutRepository(directory: directory)
        let loaded = try await requireLoad(reader)
        XCTAssertEqual(loaded.snapshot.revision, highest.revision)
        XCTAssertEqual(loaded.snapshot.pages, [[.app("new")]])

        let finishResult = try await repository.finish()
        let finished = try XCTUnwrap(finishResult)
        XCTAssertEqual(finished.revision, highest.revision)
        do {
            _ = try await repository.update([[.app("not-accepted")]])
            XCTFail("Updates must stop after finish")
        } catch LayoutRepository.Error.closed {
            // Expected: finish is the termination/update barrier.
        }
    }

    func testLegacyPagesVersionFileMigratesExplicitlyAndPreservesOriginalBytes() async throws {
        let original = Data(#"{"version":1,"pages":[[{"app":"legacy"}]]}"#.utf8)
        try original.write(to: primaryURL)
        let repository = LayoutRepository(directory: directory)

        let migrated = try await requireLoad(repository)
        XCTAssertEqual(migrated.source, .legacy)
        XCTAssertEqual(migrated.snapshot.pages, [[.app("legacy")]])
        XCTAssertEqual(migrated.snapshot.revision, 1)
        XCTAssertEqual(migrated.preservedPrimaryURL, primaryURL)
        XCTAssertEqual(try Data(contentsOf: primaryURL), original, "Loading alone must not rewrite the old file")

        let saved = try await repository.save([[.app("legacy"), .app("new")]])
        XCTAssertEqual(saved.revision, migrated.snapshot.revision + 1)
        let modern = try JSONDecoder().decode(LayoutRepository.Snapshot.self, from: Data(contentsOf: primaryURL))
        XCTAssertEqual(modern, saved)

        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        let preserved = try XCTUnwrap(contents.first {
            $0.lastPathComponent.hasPrefix("layout.legacy-v1-")
        })
        XCTAssertEqual(try Data(contentsOf: preserved), original)
    }

    func testPreferredURLsAndRecoveryRoundTripAcrossRepositoryInstances() async throws {
        let preferredURL = URL(fileURLWithPath: "/Users/test/Applications/Preferred.app")
        let recovery = LayoutRecovery(
            applications: [
                "com.example.missing": LayoutRecovery.Application(
                    container: .main(page: 0),
                    index: 1,
                    successorID: Entry.app("com.example.next").id,
                    ordinal: 1,
                    layoutRevision: 3
                ),
            ],
            layoutRevision: 3
        )
        let pages = [[Entry.app("com.example.first"), .app("com.example.next")]]
        let writer = LayoutRepository(directory: directory)
        let saved = try await writer.save(
            pages,
            preferredURLs: ["com.example.missing": preferredURL],
            recovery: recovery
        )

        let reader = LayoutRepository(directory: directory)
        let loaded = try await requireLoad(reader)
        XCTAssertEqual(loaded.snapshot, saved)
        XCTAssertEqual(loaded.snapshot.schemaVersion, 2)
        XCTAssertEqual(loaded.snapshot.preferredURLs, ["com.example.missing": preferredURL])
        XCTAssertEqual(loaded.snapshot.recovery, recovery)
    }

    func testSchemaV1WithMissingOptionalFieldsLoadsAndUpgradesOnSave() async throws {
        let original = Data(#"{"schemaVersion":1,"revision":7,"pages":[[{"app":"legacy-v1"}]],"updatedAt":0}"#.utf8)
        try original.write(to: primaryURL)
        let repository = LayoutRepository(directory: directory)

        let loaded = try await requireLoad(repository)
        XCTAssertEqual(loaded.source, .primary)
        XCTAssertEqual(loaded.snapshot.schemaVersion, 1)
        XCTAssertEqual(loaded.snapshot.revision, 7)
        XCTAssertEqual(loaded.snapshot.pages, [[.app("legacy-v1")]])
        XCTAssertTrue(loaded.snapshot.preferredURLs.isEmpty)
        XCTAssertEqual(loaded.snapshot.recovery, LayoutRecovery())
        XCTAssertEqual(try Data(contentsOf: primaryURL), original)

        let saved = try await repository.save(
            loaded.snapshot.pages,
            preferredURLs: loaded.snapshot.preferredURLs,
            recovery: loaded.snapshot.recovery
        )
        XCTAssertEqual(saved.schemaVersion, LayoutRepository.currentSchemaVersion)
        XCTAssertEqual(saved.revision, 8)
        let reread = try await requireLoad(LayoutRepository(directory: directory))
        XCTAssertEqual(reread.snapshot.schemaVersion, 2)
    }

    private func requireLoad(_ repository: LayoutRepository) async throws -> LayoutRepository.LoadResult {
        let result = try await repository.load()
        return try XCTUnwrap(result)
    }

    @discardableResult
    private func writeSnapshot(_ snapshot: LayoutRepository.Snapshot, to url: URL) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
        return data
    }
}
