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
}
