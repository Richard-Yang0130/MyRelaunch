import Foundation

/// Opt-in, in-process acceptance driver for real launcher open/close cycles.
/// It never launches other applications, writes result files, edits layout, or
/// terminates the app. External tools can use the printed timestamps to sample
/// memory with `footprint`/`ps`; this type deliberately reads no process memory.
@MainActor
final class PerformanceBenchmark {
    struct Configuration: Equatable {
        static let defaultIterations = 100

        let iterations: Int
        let startupTimeout: TimeInterval
        let cycleTimeout: TimeInterval

        init?(
            environment: [String: String],
            startupTimeout: TimeInterval = 60,
            cycleTimeout: TimeInterval = 10
        ) {
            guard environment["MYRELAUNCH_BENCHMARK"] == "1" else { return nil }
            if let raw = environment["MYRELAUNCH_BENCHMARK_ITERATIONS"],
               let requested = Int(raw), requested > 0 {
                iterations = requested
            } else {
                iterations = Self.defaultIterations
            }
            self.startupTimeout = startupTimeout
            self.cycleTimeout = cycleTimeout
        }
    }

    private let configuration: Configuration
    private let model: RelaunchModel
    private let probe: PerformanceProbe
    private let showAction: () -> Void
    private let hideAction: () -> Void
    private var task: Task<Void, Never>?

    @discardableResult
    static func startIfEnabled(
        environment: [String: String],
        model: RelaunchModel,
        probe: PerformanceProbe? = nil,
        show: @escaping () -> Void,
        hide: @escaping () -> Void
    ) -> PerformanceBenchmark? {
        guard let configuration = Configuration(environment: environment) else { return nil }
        let benchmark = PerformanceBenchmark(
            configuration: configuration,
            model: model,
            probe: probe ?? .shared,
            showAction: show,
            hideAction: hide
        )
        benchmark.start()
        return benchmark
    }

    private init(
        configuration: Configuration,
        model: RelaunchModel,
        probe: PerformanceProbe,
        showAction: @escaping () -> Void,
        hideAction: @escaping () -> Void
    ) {
        self.configuration = configuration
        self.model = model
        self.probe = probe
        self.showAction = showAction
        self.hideAction = hideAction
    }

    private func start() {
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.run()
            self.task = nil
        }
    }

    private func run() async {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "My Relaunch performance benchmark"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }
        write("MyRelaunch benchmark accepted iterations=\(configuration.iterations) pid=\(ProcessInfo.processInfo.processIdentifier)")
        guard await waitUntil(timeout: configuration.startupTimeout, condition: {
            model.isStableForBenchmark
        }) else {
            write("MyRelaunch benchmark end=\(timestamp()) status=failed stage=startupStable state=\(model.benchmarkState)")
            return
        }

        // Normalize an initially visible launcher before the measured baseline.
        // This is a real hide with a real completion, not a timed warm-up delay.
        if model.visibility != .hidden {
            hideAction()
            guard await waitUntil(timeout: configuration.cycleTimeout, condition: {
                model.visibility == .hidden
            }) else {
                write("MyRelaunch benchmark end=\(timestamp()) status=failed stage=initialHide")
                return
            }
        }

        var latestSession = probe.openCloseTimestamps.last?.session.rawValue ?? 0
        var warmOpenSamples: [UInt64] = []
        var animationSamples: [UInt64] = []
        var openCloseCount = 0
        let baseline = timestamp()
        write("MyRelaunch benchmark baseline=\(baseline) iterations=\(configuration.iterations) pid=\(ProcessInfo.processInfo.processIdentifier)")

        for iteration in 1...configuration.iterations {
            guard !Task.isCancelled else {
                report(
                    status: "cancelled",
                    iteration: iteration,
                    stage: "cancelled",
                    warmOpenSamples: warmOpenSamples,
                    animationSamples: animationSamples,
                    openCloseCount: openCloseCount
                )
                return
            }

            showAction()
            guard await waitUntil(timeout: configuration.cycleTimeout, condition: {
                model.visibility == .visible
            }) else {
                report(
                    status: "failed",
                    iteration: iteration,
                    stage: "showAnimation",
                    warmOpenSamples: warmOpenSamples,
                    animationSamples: animationSamples,
                    openCloseCount: openCloseCount
                )
                return
            }

            hideAction()
            guard await waitUntil(timeout: configuration.cycleTimeout, condition: {
                model.visibility == .hidden
                    && (probe.openCloseTimestamps.last?.session.rawValue ?? latestSession) > latestSession
            }) else {
                report(
                    status: "failed",
                    iteration: iteration,
                    stage: "hideCompletion",
                    warmOpenSamples: warmOpenSamples,
                    animationSamples: animationSamples,
                    openCloseCount: openCloseCount
                )
                return
            }

            guard let completed = probe.openCloseTimestamps.last,
                  completed.session.rawValue > latestSession else {
                report(
                    status: "failed",
                    iteration: iteration,
                    stage: "openCloseSample",
                    warmOpenSamples: warmOpenSamples,
                    animationSamples: animationSamples,
                    openCloseCount: openCloseCount
                )
                return
            }
            latestSession = completed.session.rawValue
            openCloseCount += 1

            if completed.kind == .warm,
               let firstFrame = completed.firstFrameCommit,
               firstFrame.monotonicNanoseconds >= completed.input.monotonicNanoseconds {
                warmOpenSamples.append(
                    firstFrame.monotonicNanoseconds - completed.input.monotonicNanoseconds
                )
            }
            if let animationComplete = completed.animationComplete,
               animationComplete.monotonicNanoseconds >= completed.input.monotonicNanoseconds {
                animationSamples.append(
                    animationComplete.monotonicNanoseconds - completed.input.monotonicNanoseconds
                )
            }
        }

        report(
            status: "completed",
            iteration: configuration.iterations,
            stage: "complete",
            warmOpenSamples: warmOpenSamples,
            animationSamples: animationSamples,
            openCloseCount: openCloseCount
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        condition: () -> Bool
    ) async -> Bool {
        let timeoutNanoseconds = UInt64(max(0, timeout) * 1_000_000_000)
        let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if condition() { return true }
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }

    private func report(
        status: String,
        iteration: Int,
        stage: String,
        warmOpenSamples: [UInt64],
        animationSamples: [UInt64],
        openCloseCount: Int
    ) {
        let warm = summary(warmOpenSamples)
        let animation = summary(animationSamples)
        write(
            "MyRelaunch benchmark end=\(timestamp()) status=\(status) iteration=\(iteration) stage=\(stage) "
                + "warmOpen.samples=\(warm.sampleCount) warmOpen.p95_ms=\(milliseconds(warm.p95Milliseconds)) "
                + "animationComplete.samples=\(animation.sampleCount) animationComplete.p95_ms=\(milliseconds(animation.p95Milliseconds)) "
                + "openClose.count=\(openCloseCount)"
        )
    }

    /// Nearest-rank P95, matching PerformanceProbe.Summary. Samples are retained
    /// by this explicitly enabled driver so custom iteration counts are not
    /// constrained by PerformanceProbe's bounded history window.
    private func summary(_ samples: [UInt64]) -> PerformanceProbe.Summary {
        guard !samples.isEmpty else {
            return PerformanceProbe.Summary(sampleCount: 0, p95Milliseconds: nil)
        }
        let sorted = samples.sorted()
        let rank = Int((Double(sorted.count) * 0.95).rounded(.up))
        let p95 = sorted[max(0, rank - 1)]
        return PerformanceProbe.Summary(
            sampleCount: sorted.count,
            p95Milliseconds: Double(p95) / 1_000_000
        )
    }

    private func milliseconds(_ value: Double?) -> String {
        guard let value else { return "NA" }
        return String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    private func write(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}
