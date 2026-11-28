import Foundation
import os

/// Main-actor opening/signpost instrumentation with bounded, queryable samples.
///
/// The signposter uses static event names and signpost IDs only; no `Logger` or
/// interpolated OSLog message is required on the interaction path. Pass
/// `signposter: nil` to disable tracing while retaining in-memory measurements.
@MainActor
final class PerformanceProbe {
    struct Timestamp: Equatable, Comparable {
        /// Monotonic time used for intervals. It is not wall-clock time.
        let monotonicNanoseconds: UInt64
        /// Wall-clock time for correlating external memory snapshots.
        let wallClock: Date

        static func now() -> Timestamp {
            Timestamp(
                monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                wallClock: Date()
            )
        }

        static func < (lhs: Timestamp, rhs: Timestamp) -> Bool {
            lhs.monotonicNanoseconds < rhs.monotonicNanoseconds
        }
    }

    enum OpeningKind: Equatable {
        case cold
        case warm
    }

    struct Opening: Hashable {
        let rawValue: UInt64

        fileprivate init(rawValue: UInt64) {
            self.rawValue = rawValue
        }
    }

    enum Metric: CaseIterable {
        /// Input to first-frame commit for warm openings only.
        case warmOpen
        /// Input to opening-animation completion.
        case animationComplete
        case pagingHitch
        case dragHitch
    }

    enum HitchKind {
        case paging
        case drag
    }

    struct Summary: Equatable {
        let sampleCount: Int
        /// Nearest-rank P95. Nil when there are no valid samples.
        let p95Milliseconds: Double?
        /// DESIGN.md performance conclusions require at least 30 valid samples.
        var meetsMinimumSampleCount: Bool { sampleCount >= 30 }
    }

    /// Timestamps retained for an external 100-open/close memory harness.
    /// This type deliberately contains no memory reading or private API calls.
    struct OpenCloseTimestamps: Equatable {
        let session: Opening
        let kind: OpeningKind
        let input: Timestamp
        let show: Timestamp?
        let firstFrameCommit: Timestamp?
        let animationComplete: Timestamp?
        let closed: Timestamp
    }

    private enum Phase {
        case input
        case shown
        case firstFrameCommitted
        case animationComplete
    }

    private struct ActiveOpening {
        let session: Opening
        let kind: OpeningKind
        let input: Timestamp
        let signpostID: OSSignpostID?
        var phase: Phase = .input
        var show: Timestamp?
        var firstFrameCommit: Timestamp?
        var animationComplete: Timestamp?

        var inputToShow: OSSignpostIntervalState?
        var showToFirstFrame: OSSignpostIntervalState?
        var inputToFirstFrame: OSSignpostIntervalState?
        var firstFrameToAnimation: OSSignpostIntervalState?
        var inputToAnimation: OSSignpostIntervalState?

        var latestTimestamp: Timestamp {
            animationComplete ?? firstFrameCommit ?? show ?? input
        }
    }

    static let shared = PerformanceProbe()

    private let signposter: OSSignposter?
    private var nextSession: UInt64 = 0
    private var active: ActiveOpening?
    private var warmOpenWindow: PerformanceRing<UInt64>
    private var animationWindow: PerformanceRing<UInt64>
    private var pagingHitchWindow: PerformanceRing<UInt64>
    private var dragHitchWindow: PerformanceRing<UInt64>
    private var openCloseWindow: PerformanceRing<OpenCloseTimestamps>

    /// The default retains 120 samples, enough for the 100-cycle memory run.
    /// Smaller requests are clamped to the 30-sample minimum from DESIGN.md.
    init(
        windowCapacity: Int = 120,
        signposter: OSSignposter? = OSSignposter(
            subsystem: "com.myrelaunch.launchpad",
            category: "Performance"
        )
    ) {
        let capacity = max(30, windowCapacity)
        self.signposter = signposter
        warmOpenWindow = PerformanceRing(capacity: capacity)
        animationWindow = PerformanceRing(capacity: capacity)
        pagingHitchWindow = PerformanceRing(capacity: capacity)
        dragHitchWindow = PerformanceRing(capacity: capacity)
        openCloseWindow = PerformanceRing(capacity: capacity)
    }

    /// Starts at the user input, before window placement/preparation work.
    /// Beginning another opening supersedes all callbacks for the previous one.
    func beginOpening(
        kind: OpeningKind = .warm,
        inputAt timestamp: Timestamp = .now()
    ) -> Opening {
        if var previous = active {
            emit("OpeningSuperseded", for: previous)
            endOutstandingIntervals(&previous)
        }

        nextSession &+= 1
        let session = Opening(rawValue: nextSession)
        var opening = ActiveOpening(
            session: session,
            kind: kind,
            input: timestamp,
            signpostID: signposter?.makeSignpostID()
        )
        if let signposter, let id = opening.signpostID {
            opening.inputToShow = signposter.beginInterval("InputToShow", id: id)
            opening.inputToFirstFrame = signposter.beginInterval("InputToFirstFrameCommit", id: id)
            opening.inputToAnimation = signposter.beginInterval("InputToAnimationComplete", id: id)
            signposter.emitEvent("Input", id: id)
        }
        active = opening
        return session
    }

    /// Marks `makeKeyAndOrderFront` (or equivalent) returning to the caller.
    @discardableResult
    func markShow(_ session: Opening, at timestamp: Timestamp = .now()) -> Bool {
        guard var opening = active,
              opening.session == session,
              opening.phase == .input,
              timestamp >= opening.input else { return false }

        if let signposter, let id = opening.signpostID {
            signposter.emitEvent("Show", id: id)
            if let state = opening.inputToShow {
                signposter.endInterval("InputToShow", state)
                opening.inputToShow = nil
            }
            opening.showToFirstFrame = signposter.beginInterval("ShowToFirstFrameCommit", id: id)
        }
        opening.show = timestamp
        opening.phase = .shown
        active = opening
        return true
    }

    /// Marks the actual first Core Animation/SwiftUI frame commit, not merely
    /// the window-ordering call. Warm-open P95 is input to this timestamp.
    @discardableResult
    func markFirstFrameCommit(_ session: Opening, at timestamp: Timestamp = .now()) -> Bool {
        guard var opening = active,
              opening.session == session,
              opening.phase == .shown,
              let show = opening.show,
              timestamp >= show else { return false }

        if let signposter, let id = opening.signpostID {
            signposter.emitEvent("FirstFrameCommit", id: id)
            if let state = opening.showToFirstFrame {
                signposter.endInterval("ShowToFirstFrameCommit", state)
                opening.showToFirstFrame = nil
            }
            if let state = opening.inputToFirstFrame {
                signposter.endInterval("InputToFirstFrameCommit", state)
                opening.inputToFirstFrame = nil
            }
            opening.firstFrameToAnimation = signposter.beginInterval(
                "FirstFrameCommitToAnimationComplete",
                id: id
            )
        }
        if opening.kind == .warm {
            warmOpenWindow.append(timestamp.monotonicNanoseconds - opening.input.monotonicNanoseconds)
        }
        opening.firstFrameCommit = timestamp
        opening.phase = .firstFrameCommitted
        active = opening
        return true
    }

    /// Marks the generation-gated opening animation completion.
    @discardableResult
    func markAnimationComplete(_ session: Opening, at timestamp: Timestamp = .now()) -> Bool {
        guard var opening = active,
              opening.session == session,
              opening.phase == .firstFrameCommitted,
              let firstFrame = opening.firstFrameCommit,
              timestamp >= firstFrame else { return false }

        if let signposter, let id = opening.signpostID {
            signposter.emitEvent("AnimationComplete", id: id)
            if let state = opening.firstFrameToAnimation {
                signposter.endInterval("FirstFrameCommitToAnimationComplete", state)
                opening.firstFrameToAnimation = nil
            }
            if let state = opening.inputToAnimation {
                signposter.endInterval("InputToAnimationComplete", state)
                opening.inputToAnimation = nil
            }
        }
        animationWindow.append(timestamp.monotonicNanoseconds - opening.input.monotonicNanoseconds)
        opening.animationComplete = timestamp
        opening.phase = .animationComplete
        active = opening
        return true
    }

    /// Marks the window fully hidden. The returned timestamps let an external
    /// harness pair memory snapshots without this probe reading process memory.
    @discardableResult
    func markClosed(_ session: Opening, at timestamp: Timestamp = .now()) -> OpenCloseTimestamps? {
        guard var opening = active,
              opening.session == session,
              timestamp >= opening.latestTimestamp else { return nil }

        emit("Closed", for: opening)
        endOutstandingIntervals(&opening)
        let timestamps = OpenCloseTimestamps(
            session: session,
            kind: opening.kind,
            input: opening.input,
            show: opening.show,
            firstFrameCommit: opening.firstFrameCommit,
            animationComplete: opening.animationComplete,
            closed: timestamp
        )
        openCloseWindow.append(timestamps)
        active = nil
        return timestamps
    }

    /// Records a measured hitch in milliseconds. Non-positive, non-finite and
    /// unrepresentable values are ignored instead of creating empty samples.
    func recordHitch(_ kind: HitchKind, milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds > 0 else { return }
        let nanoseconds = milliseconds * 1_000_000
        guard nanoseconds < Double(UInt64.max) else { return }
        let sample = UInt64(nanoseconds)
        guard sample > 0 else { return }

        switch kind {
        case .paging:
            pagingHitchWindow.append(sample)
            signposter?.emitEvent("PagingHitch")
        case .drag:
            dragHitchWindow.append(sample)
            signposter?.emitEvent("DragHitch")
        }
    }

    func summary(for metric: Metric) -> Summary {
        let samples: [UInt64]
        switch metric {
        case .warmOpen: samples = warmOpenWindow.ordered
        case .animationComplete: samples = animationWindow.ordered
        case .pagingHitch: samples = pagingHitchWindow.ordered
        case .dragHitch: samples = dragHitchWindow.ordered
        }
        guard !samples.isEmpty else { return Summary(sampleCount: 0, p95Milliseconds: nil) }
        let sorted = samples.sorted()
        let rank = Int((Double(sorted.count) * 0.95).rounded(.up))
        let p95 = sorted[max(0, rank - 1)]
        return Summary(
            sampleCount: sorted.count,
            p95Milliseconds: Double(p95) / 1_000_000
        )
    }

    /// Oldest-to-newest timestamps, bounded by the same fixed window capacity.
    var openCloseTimestamps: [OpenCloseTimestamps] {
        openCloseWindow.ordered
    }

    private func emit(_ name: StaticString, for opening: ActiveOpening) {
        guard let signposter, let id = opening.signpostID else { return }
        signposter.emitEvent(name, id: id)
    }

    /// os_signpost has no cancellation state; close any unfinished intervals so
    /// interrupted openings do not leak open intervals into an Instruments trace.
    private func endOutstandingIntervals(_ opening: inout ActiveOpening) {
        guard let signposter else { return }
        if let state = opening.inputToShow {
            signposter.endInterval("InputToShow", state)
            opening.inputToShow = nil
        }
        if let state = opening.showToFirstFrame {
            signposter.endInterval("ShowToFirstFrameCommit", state)
            opening.showToFirstFrame = nil
        }
        if let state = opening.inputToFirstFrame {
            signposter.endInterval("InputToFirstFrameCommit", state)
            opening.inputToFirstFrame = nil
        }
        if let state = opening.firstFrameToAnimation {
            signposter.endInterval("FirstFrameCommitToAnimationComplete", state)
            opening.firstFrameToAnimation = nil
        }
        if let state = opening.inputToAnimation {
            signposter.endInterval("InputToAnimationComplete", state)
            opening.inputToAnimation = nil
        }
    }
}

/// A fixed allocation ring whose iteration order is oldest to newest.
private struct PerformanceRing<Element> {
    private let capacity: Int
    private var storage: [Element?]
    private var cursor = 0
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        storage = Array(repeating: nil, count: max(1, capacity))
    }

    mutating func append(_ element: Element) {
        storage[cursor] = element
        cursor = (cursor + 1) % capacity
        count = min(count + 1, capacity)
    }

    var ordered: [Element] {
        guard count > 0 else { return [] }
        let start = (cursor - count + capacity) % capacity
        return (0..<count).map { offset in
            storage[(start + offset) % capacity]!
        }
    }
}
