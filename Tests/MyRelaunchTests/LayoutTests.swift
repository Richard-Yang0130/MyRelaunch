import XCTest
@testable import MyRelaunch

final class LayoutTests: XCTestCase {
    func testNormalizeCascadesOverflowIntoFollowingPage() {
        let pages = [
            [Entry.app("a"), .app("b"), .app("c")],
            [Entry.app("d")],
        ]
        let result = Layout.normalize(pages, capacity: 2, removeEmpty: true)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0], [.app("a"), .app("b")])
        XCTAssertEqual(result[1], [.app("c"), .app("d")])
    }

    func testNormalizeAlwaysKeepsOnePage() {
        XCTAssertEqual(Layout.normalize([], capacity: 18, removeEmpty: true).count, 1)
        XCTAssertEqual(Layout.normalize([[]], capacity: 18, removeEmpty: true).count, 1)
    }

    func testReconcileRemovesUnknownAndDuplicateAppsAndAppendsNewApps() {
        let catalog = ["a": makeApp("a"), "b": makeApp("b"), "c": makeApp("c")]
        let folder = Folder(name: "Group", apps: ["b", "b", "missing"])
        let pages = [[Entry.app("a"), .app("a"), .folder(folder), .app("missing")]]
        let result = Layout.reconcile(pages, catalog: catalog, capacity: 18)
        XCTAssertEqual(flattenIDs(result).sorted(), ["a", "b", "c"])
        XCTAssertEqual(Set(flattenIDs(result)).count, 3)
    }

    func testMergeTwoAppsCreatesNamedFolder() {
        let catalog = ["a": makeApp("a"), "b": makeApp("b")]
        let (result, targetID) = Layout.merge(app: "b", into: Entry.app("a").id, pages: [[.app("a"), .app("b")]], catalog: catalog)
        guard case .folder(let folder) = result[0][0] else {
            return XCTFail("Expected a folder")
        }
        XCTAssertEqual(folder.apps, ["a", "b"])
        XCTAssertEqual(folder.name, "Utilities")
        XCTAssertEqual(targetID, Entry.folder(folder).id)
    }

    func testDissolveTurnsSingleAppFolderBackIntoAppAndRemovesEmptyFolder() {
        let single = Folder(name: "Single", apps: ["a"])
        let empty = Folder(name: "Empty", apps: [])
        let singleResult = Layout.dissolve(folder: single.id, in: [[.folder(single)]])
        XCTAssertEqual(singleResult[0], [.app("a")])
        let emptyResult = Layout.dissolve(folder: empty.id, in: [[.folder(empty)]])
        XCTAssertTrue(emptyResult[0].isEmpty)
    }

    func testLayoutStoreUsesIndependentDirectory() {
        XCTAssertEqual(LayoutStore.directory.lastPathComponent, "MyRelaunch")
        XCTAssertNotEqual(LayoutStore.directory.lastPathComponent, "Relaunch")
    }

    func testMissingAppDoesNotConsumeCapacityAndRestoresOriginalSlot() {
        let original = [[Entry.app("a"), .app("b")], [.app("c")]]
        let withoutB = ["a": makeApp("a"), "c": makeApp("c")]

        let missing = Layout.reconcileWithRecovery(original, catalog: withoutB, capacity: 2)
        XCTAssertEqual(missing.pages, [[.app("a")], [.app("c")]])
        XCTAssertEqual(Set(flattenIDs(missing.pages)), Set(["a", "c"]))
        XCTAssertEqual(missing.recovery.applications["b"]?.container, .main(page: 0))
        XCTAssertEqual(missing.recovery.applications["b"]?.index, 1)
        XCTAssertEqual(missing.recovery.applications["b"]?.successorID, Entry.app("c").id)

        let restored = Layout.reconcileWithRecovery(
            missing.pages,
            catalog: ["a": makeApp("a"), "b": makeApp("b"), "c": makeApp("c")],
            capacity: 2,
            recovery: missing.recovery
        )
        XCTAssertEqual(restored.pages, original)
        XCTAssertTrue(restored.recovery.applications.isEmpty)
    }

    func testReinstalledAppUsesOriginalSuccessorAfterLayoutEdit() {
        let missing = Layout.reconcileWithRecovery(
            [[.app("a"), .app("b"), .app("c")]],
            catalog: ["a": makeApp("a"), "c": makeApp("c")],
            capacity: 3
        )
        var recovery = missing.recovery
        recovery.markEdited()

        let restored = Layout.reconcileWithRecovery(
            [[.app("c"), .app("a")]],
            catalog: ["a": makeApp("a"), "b": makeApp("b"), "c": makeApp("c")],
            capacity: 3,
            recovery: recovery
        )
        XCTAssertEqual(restored.pages, [[.app("b"), .app("c"), .app("a")]])
    }

    func testReinstalledAppUsesContainerEndWhenSuccessorIsUnavailable() {
        let missing = Layout.reconcileWithRecovery(
            [[.app("a"), .app("b")], [.app("c"), .app("d")]],
            catalog: ["a": makeApp("a"), "b": makeApp("b"), "c": makeApp("c")],
            capacity: 4
        )
        var recovery = missing.recovery
        recovery.markEdited()

        let restored = Layout.reconcileWithRecovery(
            [[.app("b"), .app("a")], [.app("c")]],
            catalog: [
                "a": makeApp("a"), "b": makeApp("b"),
                "c": makeApp("c"), "d": makeApp("d"),
            ],
            capacity: 4,
            recovery: recovery
        )
        XCTAssertEqual(restored.pages, [[.app("b"), .app("a")], [.app("c"), .app("d")]])
    }

    func testFolderAppRecoveryAndMissingContainerFallback() {
        let folder = Folder(name: "Group", apps: ["a", "b", "c"])
        let missing = Layout.reconcileWithRecovery(
            [[.folder(folder)]],
            catalog: ["a": makeApp("a"), "c": makeApp("c")],
            capacity: 18
        )
        XCTAssertEqual(Layout.folder(folder.id, in: missing.pages)?.apps, ["a", "c"])
        XCTAssertEqual(missing.recovery.applications["b"]?.container, .folder(folder.id))
        XCTAssertEqual(missing.recovery.applications["b"]?.successorID, "c")

        let restored = Layout.reconcileWithRecovery(
            missing.pages,
            catalog: ["a": makeApp("a"), "b": makeApp("b"), "c": makeApp("c")],
            capacity: 18,
            recovery: missing.recovery
        )
        XCTAssertEqual(Layout.folder(folder.id, in: restored.pages)?.apps, ["a", "b", "c"])

        var editedRecovery = missing.recovery
        editedRecovery.markEdited()
        let withoutContainer = Layout.reconcileWithRecovery(
            [[.app("x")]],
            catalog: ["x": makeApp("x"), "b": makeApp("b")],
            capacity: 18,
            recovery: editedRecovery
        )
        XCTAssertEqual(withoutContainer.pages, [[.app("x"), .app("b")]])
    }
}
