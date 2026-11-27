import XCTest
@testable import MyRelaunch

final class MetricsTests: XCTestCase {
    private let grid = GridMetrics(size: CGSize(width: 1440, height: 900), cols: 6, rows: 3)

    func testCapacityAndCellSlotRoundTrip() {
        XCTAssertEqual(grid.capacity, 18)
        for slot in 0..<grid.capacity {
            XCTAssertEqual(grid.slot(at: grid.cellCenter(slot)), slot)
        }
    }

    func testPointsOutsideGridDoNotResolveToSlot() {
        XCTAssertNil(grid.slot(at: .zero))
        XCTAssertNil(grid.slot(at: CGPoint(x: grid.W - 1, y: 1)))
    }

    func testFolderPagingAndPanelGeometry() {
        let folder = FolderMetrics(grid: grid, count: 50)
        XCTAssertEqual(folder.cols, 6)
        XCTAssertEqual(folder.capacity, 18)
        XCTAssertEqual(folder.pages, 3)
        XCTAssertEqual(folder.rows, 3)
        XCTAssertEqual(folder.panelRect.midX, grid.W / 2)
        XCTAssertEqual(folder.panelRect.midY, grid.H / 2)
    }
}
