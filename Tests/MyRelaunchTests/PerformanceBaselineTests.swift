import XCTest
@testable import MyRelaunch

/// Repeat with: swift test --filter PerformanceBaselineTests
/// Record hardware, macOS version, cache state and XCTest measurements with each report.
/// There are deliberately no timing thresholds: these tests record baselines only.
final class PerformanceBaselineTests: XCTestCase {
    private lazy var apps500: [AppInfo] = (0..<500).map {
        makeApp("com.example.app\($0)", name: "Application \($0) Developer Tools", category: "Developer Tools")
    }

    func testSearch500ApplicationsBaseline() {
        let index = Search.Index(apps500)
        // Batch warm-index queries so a fast run still spans a useful clock interval.
        measure {
            for _ in 0..<8 { _ = index.rank("app") }
        }
    }

    func testSearchIndexBuild500ApplicationsBaseline() {
        let apps = apps500
        measure {
            for _ in 0..<8 { _ = Search.Index(apps) }
        }
    }

    func testNormalize500EntriesBaseline() {
        let pages = [apps500.map { Entry.app($0.id) }]
        measure {
            for _ in 0..<8 { _ = Layout.normalize(pages, capacity: 35, removeEmpty: true) }
        }
    }

    func testGridHitTestingBaseline() {
        let grid = GridMetrics(size: CGSize(width: 2560, height: 1440), cols: 7, rows: 5)
        let points = (0..<grid.capacity).map(grid.cellCenter)
        measure {
            for _ in 0..<1_000 {
                for point in points { _ = grid.slot(at: point) }
            }
        }
    }
}
