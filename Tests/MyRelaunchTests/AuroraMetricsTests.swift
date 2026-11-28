import CoreGraphics
import XCTest
@testable import MyRelaunch

final class AuroraMetricsTests: XCTestCase {
    private let standard = GridMetrics()

    func testStandardDesktopGeometry() {
        XCTAssertEqual(standard.size, CGSize(width: 1440, height: 900))
        XCTAssertEqual(standard.cols, 6)
        XCTAssertEqual(standard.rows, 3)
        XCTAssertEqual(standard.capacity, 18)
        XCTAssertEqual(standard.gridWidth, 1120)
        XCTAssertEqual(standard.cellH, 112)
        XCTAssertEqual(standard.iconSize, 68)
        XCTAssertEqual(standard.labelFont, 12)
        XCTAssertEqual(standard.searchWidth, 370)
        XCTAssertEqual(standard.focusedSearchWidth, 440)
        XCTAssertEqual(standard.searchHeight, 44)
        XCTAssertEqual(standard.searchCornerRadius, 15)
    }

    func testCustomColumnsAndRowsRemainEffective() {
        let grid = GridMetrics(size: CGSize(width: 1440, height: 900), cols: 7, rows: 4)
        XCTAssertEqual(grid.cols, 7)
        XCTAssertEqual(grid.rows, 4)
        XCTAssertEqual(grid.capacity, 28)
        for slot in 0..<grid.capacity {
            XCTAssertEqual(grid.slot(at: grid.cellCenter(slot)), slot)
        }
    }

    func testCompactDesktopKeepsCompleteRowsAndSmallerIcons() {
        let grid = GridMetrics(size: CGSize(width: 1440, height: 700), cols: 6, rows: 3)
        XCTAssertEqual(grid.cellH, 96)
        XCTAssertEqual(grid.iconSize, 56)
        XCTAssertLessThan(grid.bottom, grid.dotsY)
        for slot in 0..<grid.capacity {
            XCTAssertEqual(grid.slot(at: grid.cellCenter(slot)), slot)
        }
    }

    func testGridHitTestingRejectsChromeAndOutsidePoints() {
        XCTAssertNil(standard.slot(at: .zero))
        XCTAssertNil(standard.slot(at: CGPoint(x: standard.W / 2, y: standard.searchY)))
        XCTAssertNil(standard.slot(at: CGPoint(x: standard.W - 1, y: standard.top + 1)))
        XCTAssertNil(standard.slot(at: CGPoint(x: standard.W / 2, y: standard.dotsY)))
    }

    func testFolderUses560PointFourColumnPanel() {
        let onePage = FolderMetrics(grid: standard, count: 5)
        XCTAssertEqual(onePage.panelRect.width, 560)
        XCTAssertEqual(onePage.panelRect.midX, standard.W / 2)
        XCTAssertEqual(onePage.panelRect.midY, standard.H / 2)
        XCTAssertEqual(onePage.cols, 4)
        XCTAssertEqual(onePage.rows, 2)
        XCTAssertEqual(onePage.pages, 1)
        XCTAssertEqual(onePage.capacity, 12)

        let paged = FolderMetrics(grid: standard, count: 50)
        XCTAssertEqual(paged.pages, 5)
        XCTAssertEqual(paged.rows, 3)
        for slot in 0..<paged.capacity {
            let local = paged.cellCenterLocal(slot)
            let point = CGPoint(x: paged.gridOrigin.x + local.x, y: paged.gridOrigin.y + local.y)
            XCTAssertEqual(paged.slot(at: point), slot)
        }
    }

    func testVisiblePagesFollowContinuousPositionAndNeverExceedTwoPages() {
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: 2, count: 5), [2])
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: 2.25, count: 5), [2, 3])
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: 1.75, count: 5), [1, 2])
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: -0.2, count: 5), [0])
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: 4.2, count: 5), [4])
        XCTAssertEqual(AuroraPageVisibility.visiblePages(position: 0, count: 0), [])
        for position in stride(from: -0.5, through: 4.5, by: 0.05) {
            XCTAssertLessThanOrEqual(AuroraPageVisibility.visiblePages(position: position, count: 5).count, 2)
        }
    }

    @MainActor
    func testDraggedPositionMovesInBothDirectionsAndRubberBandsAtBoundaries() {
        XCTAssertEqual(
            Pager.draggedPosition(start: 1, translation: -240, width: 1200, pageCount: 3),
            1.2,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            Pager.draggedPosition(start: 1, translation: 240, width: 1200, pageCount: 3),
            0.8,
            accuracy: 0.000_001
        )
        let first = Pager.draggedPosition(start: 0, translation: 400, width: 1200, pageCount: 3)
        XCTAssertLessThan(first, 0)
        XCTAssertGreaterThan(first, -1)
        let last = Pager.draggedPosition(start: 2, translation: -400, width: 1200, pageCount: 3)
        XCTAssertGreaterThan(last, 2)
        XCTAssertLessThan(last, 3)

        XCTAssertEqual(Pager.targetPage(start: 1, current: 1.2, translation: -240, width: 1200, velocity: 0, pageCount: 3), 2)
        XCTAssertEqual(Pager.targetPage(start: 1, current: 0.8, translation: 240, width: 1200, velocity: 0, pageCount: 3), 0)
        XCTAssertEqual(Pager.targetPage(start: 0, current: first, translation: 400, width: 1200, velocity: 0, pageCount: 3), 0)
        XCTAssertEqual(Pager.targetPage(start: 2, current: last, translation: -400, width: 1200, velocity: 0, pageCount: 3), 2)
    }

    @MainActor
    func testSettlePreservesFractionalPositionAcrossRapidReversalAndConverges() {
        let pager = Pager(automaticallyAdvances: false)
        pager.trackPosition(0.35)
        pager.settle(to: 1, animated: true)
        XCTAssertEqual(pager.page, 1)
        XCTAssertEqual(pager.position, 0.35)

        pager.advanceAnimation(by: 0.05)
        let interrupted = pager.position
        XCTAssertGreaterThan(interrupted, 0.35)
        XCTAssertLessThan(interrupted, 1)

        pager.settle(to: 0, animated: true)
        XCTAssertEqual(pager.page, 0)
        XCTAssertEqual(pager.position, interrupted, "Reversal must not snap to either logical page")
        pager.advanceAnimation(by: 10)
        XCTAssertEqual(pager.position, 0)

        pager.trackPosition(1.4)
        pager.settle(to: 2, animated: true)
        pager.advanceAnimation(by: 0.04)
        let beforeNewGesture = pager.position
        pager.beginTracking()
        XCTAssertEqual(pager.position, beforeNewGesture, "A new gesture inherits the in-flight position")
    }

    func testAdaptiveScrimRangeAndIncreasedContrast() {
        XCTAssertEqual(AuroraContrast.scrimOpacity(luminance: 0, increaseContrast: false), 0.18, accuracy: 0.0001)
        XCTAssertEqual(AuroraContrast.scrimOpacity(luminance: 1, increaseContrast: false), 0.38, accuracy: 0.0001)
        XCTAssertEqual(AuroraContrast.scrimOpacity(luminance: nil, increaseContrast: false), 0.28, accuracy: 0.0001)
        XCTAssertEqual(AuroraContrast.scrimOpacity(luminance: 1, increaseContrast: true), 0.48, accuracy: 0.0001)
        XCTAssertGreaterThan(
            AuroraContrast.scrimOpacity(luminance: 1, increaseContrast: false),
            AuroraContrast.scrimOpacity(luminance: 0, increaseContrast: false)
        )
    }
}
