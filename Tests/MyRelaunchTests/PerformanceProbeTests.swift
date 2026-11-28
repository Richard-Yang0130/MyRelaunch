import XCTest
@testable import MyRelaunch

@MainActor
final class PerformanceProbeTests: XCTestCase {
    func testP95UsesNearestRankAndReportsSampleCount() {
        let probe = PerformanceProbe(windowCapacity: 30, signposter: nil)
        for milliseconds in 1...20 {
            probe.recordHitch(.paging, milliseconds: Double(milliseconds))
        }

        let summary = probe.summary(for: .pagingHitch)
        XCTAssertEqual(summary.sampleCount, 20)
        XCTAssertEqual(summary.p95Milliseconds, 19)
        XCTAssertFalse(summary.meetsMinimumSampleCount)
        XCTAssertNil(probe.summary(for: .dragHitch).p95Milliseconds)
    }

    func testFixedWindowDropsOldestSamples() {
        let probe = PerformanceProbe(windowCapacity: 30, signposter: nil)
        for milliseconds in 1...40 {
            probe.recordHitch(.paging, milliseconds: Double(milliseconds))
        }
        probe.recordHitch(.paging, milliseconds: 0)
        probe.recordHitch(.paging, milliseconds: .nan)

        let summary = probe.summary(for: .pagingHitch)
        XCTAssertEqual(summary.sampleCount, 30)
        XCTAssertTrue(summary.meetsMinimumSampleCount)
        // The retained samples are 11...40; nearest-rank P95 is the 29th value.
        XCTAssertEqual(summary.p95Milliseconds, 39)
    }

    func testOpeningIntervalsAndExternalMemoryTimestamps() throws {
        let probe = PerformanceProbe(signposter: nil)
        let warm = probe.beginOpening(inputAt: time(0))
        XCTAssertTrue(probe.markShow(warm, at: time(10)))
        XCTAssertTrue(probe.markFirstFrameCommit(warm, at: time(30)))
        XCTAssertTrue(probe.markAnimationComplete(warm, at: time(250)))
        let warmTimestamps = try XCTUnwrap(probe.markClosed(warm, at: time(500)))

        XCTAssertEqual(probe.summary(for: .warmOpen).sampleCount, 1)
        XCTAssertEqual(probe.summary(for: .warmOpen).p95Milliseconds, 30)
        XCTAssertEqual(probe.summary(for: .animationComplete).p95Milliseconds, 250)
        XCTAssertEqual(warmTimestamps.input, time(0))
        XCTAssertEqual(warmTimestamps.show, time(10))
        XCTAssertEqual(warmTimestamps.firstFrameCommit, time(30))
        XCTAssertEqual(warmTimestamps.animationComplete, time(250))
        XCTAssertEqual(warmTimestamps.closed, time(500))
        XCTAssertEqual(warmTimestamps.kind, .warm)

        let cold = probe.beginOpening(kind: .cold, inputAt: time(1_000))
        XCTAssertTrue(probe.markShow(cold, at: time(1_010)))
        XCTAssertTrue(probe.markFirstFrameCommit(cold, at: time(1_060)))
        XCTAssertTrue(probe.markAnimationComplete(cold, at: time(1_320)))
        _ = probe.markClosed(cold, at: time(1_500))

        XCTAssertEqual(probe.summary(for: .warmOpen).sampleCount, 1, "Cold opens are reported separately")
        XCTAssertEqual(probe.summary(for: .animationComplete).sampleCount, 2)
        XCTAssertEqual(probe.openCloseTimestamps.map(\.session), [warm, cold])
    }

    func testOutOfOrderAndStaleSessionCallbacksAreIgnored() throws {
        let probe = PerformanceProbe(signposter: nil)
        let old = probe.beginOpening(inputAt: time(0))
        XCTAssertFalse(probe.markFirstFrameCommit(old, at: time(20)))
        XCTAssertFalse(probe.markAnimationComplete(old, at: time(200)))
        XCTAssertTrue(probe.markShow(old, at: time(10)))
        XCTAssertFalse(probe.markShow(old, at: time(11)), "Duplicate milestones are ignored")

        let current = probe.beginOpening(inputAt: time(1_000))
        XCTAssertFalse(probe.markFirstFrameCommit(old, at: time(1_020)))
        XCTAssertNil(probe.markClosed(old, at: time(1_500)))
        XCTAssertFalse(probe.markShow(current, at: time(999)), "Backwards timestamps are ignored")
        XCTAssertTrue(probe.markShow(current, at: time(1_010)))
        XCTAssertFalse(probe.markAnimationComplete(current, at: time(1_200)))
        XCTAssertTrue(probe.markFirstFrameCommit(current, at: time(1_030)))
        XCTAssertFalse(probe.markFirstFrameCommit(current, at: time(1_031)))
        XCTAssertTrue(probe.markAnimationComplete(current, at: time(1_250)))
        XCTAssertFalse(probe.markAnimationComplete(current, at: time(1_251)))

        let completed = try XCTUnwrap(probe.markClosed(current, at: time(1_500)))
        XCTAssertEqual(completed.session, current)
        XCTAssertNil(probe.markClosed(current, at: time(1_501)))
        XCTAssertFalse(probe.markAnimationComplete(old, at: time(1_600)))
        XCTAssertEqual(probe.summary(for: .warmOpen).sampleCount, 1)
        XCTAssertEqual(probe.summary(for: .warmOpen).p95Milliseconds, 30)
        XCTAssertEqual(probe.summary(for: .animationComplete).sampleCount, 1)
        XCTAssertEqual(probe.openCloseTimestamps.map(\.session), [current])
    }

    func testDefaultWindowRetainsOneHundredOpenCloseCycles() {
        let probe = PerformanceProbe(signposter: nil)
        for cycle in 0..<100 {
            let base = Double(cycle * 1_000)
            let opening = probe.beginOpening(inputAt: time(base))
            XCTAssertTrue(probe.markShow(opening, at: time(base + 5)))
            XCTAssertTrue(probe.markFirstFrameCommit(opening, at: time(base + 25)))
            XCTAssertTrue(probe.markAnimationComplete(opening, at: time(base + 240)))
            XCTAssertNotNil(probe.markClosed(opening, at: time(base + 500)))
        }

        XCTAssertEqual(probe.openCloseTimestamps.count, 100)
        XCTAssertEqual(probe.openCloseTimestamps.first?.input, time(0))
        XCTAssertEqual(probe.openCloseTimestamps.last?.closed, time(99_500))
        XCTAssertEqual(probe.summary(for: .warmOpen).sampleCount, 100)
        XCTAssertEqual(probe.summary(for: .warmOpen).p95Milliseconds, 25)
    }

    /// Integer milliseconds keep both monotonic and wall-clock fixtures exact.
    private func time(_ milliseconds: Double) -> PerformanceProbe.Timestamp {
        PerformanceProbe.Timestamp(
            monotonicNanoseconds: UInt64(milliseconds * 1_000_000),
            wallClock: Date(timeIntervalSince1970: milliseconds / 1_000)
        )
    }
}
