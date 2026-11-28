import XCTest
@testable import MyRelaunch

final class LaunchpadStateTests: XCTestCase {
    @MainActor
    func testRapidToggleRejectsInterruptedAnimationCompletions() {
        let state = LaunchpadState(stableLayout: ["Safari"])

        let firstPresentation = state.toggle()
        XCTAssertEqual(state.visibility, .presenting)
        let interruptedDismissal = state.toggle()
        XCTAssertEqual(state.visibility, .dismissing)
        let latestPresentation = state.toggle()
        XCTAssertEqual(state.visibility, .presenting)

        XCTAssertGreaterThan(interruptedDismissal.rawValue, firstPresentation.rawValue)
        XCTAssertGreaterThan(latestPresentation.rawValue, interruptedDismissal.rawValue)
        XCTAssertFalse(state.completePresentation(firstPresentation))
        XCTAssertFalse(state.completeDismissal(interruptedDismissal))
        XCTAssertEqual(state.visibility, .presenting)
        XCTAssertTrue(state.completePresentation(latestPresentation))
        XCTAssertEqual(state.visibility, .visible)

        let latestDismissal = state.toggle()
        XCTAssertEqual(state.visibility, .dismissing)
        XCTAssertFalse(state.completePresentation(latestPresentation))
        XCTAssertTrue(state.completeDismissal(latestDismissal))
        XCTAssertFalse(state.completeDismissal(latestDismissal))
        XCTAssertEqual(state.visibility, .hidden)

        let reopened = state.toggle()
        XCTAssertGreaterThan(reopened.rawValue, latestDismissal.rawValue)
        XCTAssertEqual(state.visibility, .presenting)
    }

    @MainActor
    func testOnlyLatestGenerationCanSubmitForEachDomain() {
        let state = LaunchpadState(stableLayout: ["source"])
        var submissions: [String] = []

        let oldOpening = state.present()
        let newOpening = state.dismiss()
        XCTAssertFalse(state.commit(oldOpening) { submissions.append("old opening") })
        XCTAssertTrue(state.commit(newOpening) { submissions.append("new opening") })

        let oldScan = state.beginScan()
        let newScan = state.beginScan()
        XCTAssertGreaterThan(newScan.rawValue, oldScan.rawValue)
        XCTAssertFalse(state.commit(oldScan) { submissions.append("old scan") })
        XCTAssertTrue(state.commit(newScan) { submissions.append("new scan") })

        let oldSearch = state.setQuery("s")
        let oldRevision = state.queryRevision
        let newSearch = state.setQuery("sa")
        let newRevision = state.queryRevision
        XCTAssertGreaterThan(newSearch.rawValue, oldSearch.rawValue)
        XCTAssertGreaterThan(newRevision, oldRevision)
        XCTAssertFalse(state.commitSearch(oldSearch, queryRevision: oldRevision) { submissions.append("old search") })
        XCTAssertFalse(state.commitSearch(newSearch, queryRevision: oldRevision) { submissions.append("wrong revision") })
        XCTAssertTrue(state.commitSearch(newSearch, queryRevision: newRevision) { submissions.append("new search") })

        let oldWallpaper = state.beginWallpaper()
        let newWallpaper = state.beginWallpaper()
        XCTAssertGreaterThan(newWallpaper.rawValue, oldWallpaper.rawValue)
        XCTAssertFalse(state.commit(oldWallpaper) { submissions.append("old wallpaper") })
        XCTAssertTrue(state.commit(newWallpaper) { submissions.append("new wallpaper") })

        let oldDrag = state.beginDrag()
        let newDrag = state.beginDrag()
        XCTAssertGreaterThan(newDrag.rawValue, oldDrag.rawValue)
        XCTAssertFalse(state.commitDrag(oldDrag, to: ["old drag"]))
        XCTAssertTrue(state.commitDrag(newDrag, to: ["new drag"]))
        XCTAssertEqual(state.stableLayout, ["new drag"])
        XCTAssertFalse(state.commitDrag(newDrag, to: ["duplicate drop"]))

        XCTAssertEqual(submissions, ["new opening", "new scan", "new search", "new wallpaper"])
    }

    @MainActor
    func testQueryRevisionChangesOnlyForRealTextChanges() {
        let state = LaunchpadState(stableLayout: ["source"])
        let initialRevision = state.queryRevision

        _ = state.setQuery("")
        XCTAssertEqual(state.queryRevision, initialRevision)

        let first = state.setQuery("cal")
        let firstRevision = state.queryRevision
        XCTAssertEqual(state.setQuery("cal"), first)
        XCTAssertEqual(state.queryRevision, firstRevision)

        let second = state.setQuery("calendar")
        XCTAssertGreaterThan(second.rawValue, first.rawValue)
        XCTAssertEqual(state.queryRevision, firstRevision + 1)
        XCTAssertFalse(state.isCurrent(first))
        XCTAssertTrue(state.isCurrent(second))
    }

    @MainActor
    func testEscapeFollowsPriorityAndReturnsCloseToken() {
        let state = LaunchpadState(stableLayout: ["source"], page: 2)
        let opening = state.present()
        XCTAssertTrue(state.completePresentation(opening))

        let folderID = UUID()
        state.openFolder(folderID)
        let search = state.setQuery("Safari")
        state.setSearchSelection(1)
        state.setOrganizing(true)
        let drag = state.beginDrag()
        state.setStableLayout(["preview"])
        let revisionBeforeClearing = state.queryRevision

        XCTAssertEqual(state.handleEscape(), .cancelDrag)
        XCTAssertNil(state.dragSession)
        XCTAssertEqual(state.stableLayout, ["source"])
        XCTAssertFalse(state.isCurrent(drag))
        XCTAssertEqual(state.openFolderID, folderID)
        XCTAssertEqual(state.query, "Safari")

        XCTAssertEqual(state.handleEscape(), .closeFolder(folderID))
        XCTAssertNil(state.openFolderID)
        XCTAssertEqual(state.query, "Safari")
        XCTAssertTrue(state.isOrganizing)

        XCTAssertEqual(state.handleEscape(), .clearSearch)
        XCTAssertEqual(state.query, "")
        XCTAssertNil(state.searchSelection)
        XCTAssertEqual(state.queryRevision, revisionBeforeClearing + 1)
        XCTAssertFalse(state.isCurrent(search))
        XCTAssertTrue(state.isOrganizing)

        XCTAssertEqual(state.handleEscape(), .exitOrganizing)
        XCTAssertFalse(state.isOrganizing)
        XCTAssertEqual(state.visibility, .visible)

        let closeAction = state.handleEscape()
        guard case .closeLauncher(let dismissal) = closeAction else {
            return XCTFail("Expected Esc to close the launcher")
        }
        XCTAssertEqual(state.visibility, .dismissing)
        XCTAssertEqual(state.currentPage, 2)
        XCTAssertTrue(state.completeDismissal(dismissal))
        XCTAssertEqual(state.visibility, .hidden)
        XCTAssertEqual(state.handleEscape(), .none)
    }

    @MainActor
    func testDismissRetainsContentUntilHiddenAndInvalidatesOldResults() {
        let state = LaunchpadState(stableLayout: ["stable"], page: 1)
        state.setPage(4)
        let folderID = UUID()
        state.openFolder(folderID)
        _ = state.setQuery("old")
        let search = state.setQuery("latest")
        state.setSearchSelection(3)
        state.setOrganizing(true)
        let scan = state.beginScan()
        let wallpaper = state.beginWallpaper()
        let drag = state.beginDrag()
        state.setStableLayout(["temporary preview"])
        let revisionBeforeDismissal = state.queryRevision

        let dismissal = state.dismiss()
        var submitted = false

        XCTAssertEqual(state.visibility, .dismissing)
        XCTAssertNil(state.dragSession)
        XCTAssertEqual(state.openFolderID, folderID)
        XCTAssertEqual(state.query, "latest")
        XCTAssertEqual(state.searchSelection, 3)
        XCTAssertTrue(state.isOrganizing)
        XCTAssertEqual(state.queryRevision, revisionBeforeDismissal)
        XCTAssertEqual(state.currentPage, 4)
        XCTAssertEqual(state.stableLayout, ["stable"])
        XCTAssertTrue(state.commit(scan) {})
        XCTAssertFalse(state.commitSearch(search, queryRevision: revisionBeforeDismissal) { submitted = true })
        XCTAssertFalse(state.commit(wallpaper) { submitted = true })
        XCTAssertFalse(state.commitDrag(drag, to: ["stale drag"]))
        XCTAssertFalse(submitted)

        XCTAssertTrue(state.completeDismissal(dismissal))
        XCTAssertEqual(state.visibility, .hidden)
        XCTAssertNil(state.openFolderID)
        XCTAssertEqual(state.query, "")
        XCTAssertNil(state.searchSelection)
        XCTAssertFalse(state.isOrganizing)
        XCTAssertEqual(state.queryRevision, revisionBeforeDismissal + 1)
        XCTAssertEqual(state.currentPage, 4)
        XCTAssertEqual(state.stableLayout, ["stable"])

        let reopened = state.toggle()
        XCTAssertTrue(state.completePresentation(reopened))
        XCTAssertEqual(state.currentPage, 4)
        XCTAssertEqual(state.stableLayout, ["stable"])
        XCTAssertEqual(state.query, "")
        XCTAssertNil(state.openFolderID)
        XCTAssertFalse(state.isOrganizing)
    }

    @MainActor
    func testDismissWithoutDragPreservesStableLayoutAndPage() {
        let state = LaunchpadState(stableLayout: ["a", "b"], page: 3)
        let opening = state.present()
        XCTAssertTrue(state.completePresentation(opening))

        let dismissal = state.dismiss()
        XCTAssertEqual(state.stableLayout, ["a", "b"])
        XCTAssertEqual(state.currentPage, 3)
        XCTAssertTrue(state.completeDismissal(dismissal))
        XCTAssertEqual(state.stableLayout, ["a", "b"])
        XCTAssertEqual(state.currentPage, 3)
    }

    @MainActor
    func testCancelDragRestoresOriginalSourceAndRetiresSession() {
        let state = LaunchpadState(stableLayout: ["original"])
        let drag = state.beginDrag()
        state.setStableLayout(["optimistic preview"])

        XCTAssertEqual(state.cancelDrag(), ["original"])
        XCTAssertEqual(state.stableLayout, ["original"])
        XCTAssertNil(state.dragSession)
        XCTAssertFalse(state.isCurrent(drag))
        XCTAssertFalse(state.commitDrag(drag, to: ["late drop"]))
        XCTAssertNil(state.cancelDrag())
    }

    @MainActor
    func testEscWhileDismissingDoesNotCreateAnotherTransition() {
        let state = LaunchpadState(stableLayout: ["source"])
        _ = state.present()
        _ = state.dismiss()
        XCTAssertEqual(state.handleEscape(), .none)
        XCTAssertEqual(state.visibility, .dismissing)
    }
}
