import XCTest
@testable import MyRelaunch

/// Repeat with: swift test --filter PerformanceBaselineTests
/// Record hardware, macOS version, cache state and XCTest measurements with each report.
final class PerformanceBaselineTests: XCTestCase {
    private lazy var apps500: [AppInfo] = (0..<500).map {
        makeApp("com.example.app\($0)", name: "Application \($0) Developer Tools", category: "Developer Tools")
    }

    func testSearch500ApplicationsBaseline() {
        let apps = apps500
        measure {
            _ = Search.rank("app", in: apps)
        }
    }

    func testNormalize500EntriesBaseline() {
        let pages = [apps500.map { Entry.app($0.id) }]
        measure {
            _ = Layout.normalize(pages, capacity: 35, removeEmpty: true)
        }
    }

    func testGridHitTestingBaseline() {
        let grid = GridMetrics(size: CGSize(width: 2560, height: 1440), cols: 7, rows: 5)
        let points = (0..<grid.capacity).map(grid.cellCenter)
        measure {
            for point in points { _ = grid.slot(at: point) }
        }
    }
}
