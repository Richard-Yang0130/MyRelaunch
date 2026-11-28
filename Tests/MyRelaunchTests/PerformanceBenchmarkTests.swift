import XCTest
@testable import MyRelaunch

@MainActor
final class PerformanceBenchmarkTests: XCTestCase {
    func testBenchmarkRequiresExplicitOptIn() {
        XCTAssertNil(PerformanceBenchmark.Configuration(environment: [:]))
        XCTAssertNil(PerformanceBenchmark.Configuration(environment: ["MYRELAUNCH_BENCHMARK": "0"]))
        XCTAssertNil(PerformanceBenchmark.Configuration(environment: ["MYRELAUNCH_BENCHMARK": "true"]))
        XCTAssertNil(PerformanceBenchmark.Configuration(environment: [
            "MYRELAUNCH_BENCHMARK_ITERATIONS": "12"
        ]))
        XCTAssertNotNil(PerformanceBenchmark.Configuration(environment: [
            "MYRELAUNCH_BENCHMARK": "1"
        ]))
    }

    func testBenchmarkIterationConfigurationDefaultsToOneHundredAndAllowsOverride() throws {
        let defaultConfiguration = try XCTUnwrap(PerformanceBenchmark.Configuration(environment: [
            "MYRELAUNCH_BENCHMARK": "1"
        ]))
        XCTAssertEqual(defaultConfiguration.iterations, 100)

        let customConfiguration = try XCTUnwrap(PerformanceBenchmark.Configuration(environment: [
            "MYRELAUNCH_BENCHMARK": "1",
            "MYRELAUNCH_BENCHMARK_ITERATIONS": "12"
        ]))
        XCTAssertEqual(customConfiguration.iterations, 12)
    }

    func testInvalidBenchmarkIterationOverrideUsesDefault() throws {
        for invalid in ["0", "-1", "not-a-number"] {
            let configuration = try XCTUnwrap(PerformanceBenchmark.Configuration(environment: [
                "MYRELAUNCH_BENCHMARK": "1",
                "MYRELAUNCH_BENCHMARK_ITERATIONS": invalid
            ]))
            XCTAssertEqual(configuration.iterations, 100)
        }
    }

    func testOnlyCurrentOpeningGenerationCompletionRecordsAnimationSample() {
        let probe = PerformanceProbe(signposter: nil)
        let model = makeModel(probe: probe)

        let oldPerformanceOpening = probe.beginOpening()
        let oldGeneration = model.prepareToShow()
        XCTAssertTrue(probe.markShow(oldPerformanceOpening))
        XCTAssertTrue(probe.markFirstFrameCommit(oldPerformanceOpening))

        let currentPerformanceOpening = probe.beginOpening()
        let currentGeneration = model.prepareToShow()
        XCTAssertTrue(probe.markShow(currentPerformanceOpening))
        XCTAssertTrue(probe.markFirstFrameCommit(currentPerformanceOpening))

        XCTAssertFalse(model.completeOpeningAnimation(
            oldGeneration,
            performanceOpening: oldPerformanceOpening
        ))
        XCTAssertEqual(model.visibility, .presenting)
        XCTAssertEqual(probe.summary(for: .animationComplete).sampleCount, 0)

        XCTAssertTrue(model.completeOpeningAnimation(
            currentGeneration,
            performanceOpening: currentPerformanceOpening
        ))
        XCTAssertEqual(model.visibility, .visible)
        XCTAssertEqual(probe.summary(for: .animationComplete).sampleCount, 1)
        XCTAssertEqual(probe.openCloseTimestamps.count, 0, "Opening completion does not fabricate a close")
    }

    func testDismissedGenerationCompletionCannotRecordAnimationSample() {
        let probe = PerformanceProbe(signposter: nil)
        let model = makeModel(probe: probe)
        let performanceOpening = probe.beginOpening()
        let generation = model.prepareToShow()
        XCTAssertTrue(probe.markShow(performanceOpening))
        XCTAssertTrue(probe.markFirstFrameCommit(performanceOpening))

        model.hideNow()

        XCTAssertEqual(model.visibility, .hidden)
        XCTAssertFalse(model.completeOpeningAnimation(
            generation,
            performanceOpening: performanceOpening
        ))
        XCTAssertEqual(probe.summary(for: .animationComplete).sampleCount, 0)
    }

    /// Empty scan failures exercise only in-memory model state: no bootstrap,
    /// repository I/O, views, windows, animation scheduler, or application launch.
    private func makeModel(probe: PerformanceProbe) -> RelaunchModel {
        RelaunchModel(
            catalogService: AppCatalogService(
                roots: [],
                callbackQueue: nil,
                scanner: { _ in .failure([]) }
            ),
            iconService: CatalogIconService(callbackQueue: nil, iconProvider: { _ in nil }),
            performanceProbe: probe
        )
    }
}
