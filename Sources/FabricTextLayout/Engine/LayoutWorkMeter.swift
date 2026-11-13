internal import Synchronization

/// Where the layout work of the text engine and the timeline is counted (ES 1.10; run-17 P-LATENCY-UI): a test checks
/// a room switch, a scroll or one measurement by how much Core Text work it caused, never by how long it took
/// (docs/TESTING.md rule 4). Production passes `UnmeteredLayout`, which counts nothing.
///
/// The engine's entry points take the meter and bind it for the work they run, child tasks included, so the
/// typesetting, formula and font counts deep in the pipeline reach the meter of the call that caused them.
///
/// ```swift
/// let work = LayoutWorkCounts()
/// _ = TextLayoutEngine.measurement(of: request, meter: work)
/// #expect(work.count(of: .typesetting) == 1)
/// ```
nonisolated package protocol LayoutWorkMeter: Sendable {
    /// Records one unit of `work`.
    func record(_ work: LayoutWork)
}

/// One unit of layout work.
nonisolated package enum LayoutWork: Sendable, Hashable, CaseIterable {
    /// A request's text typeset into lines by Core Text (one per measurement and one per preparation).
    case typesetting
    /// A formula set by the maths typesetter (a formula shrunk to fit its column counts twice).
    case formulaTypesetting
    /// A Core Text font the process's font table made for a layout (`LayoutResources`, `FontTable`).
    case fontCreation
    /// A timeline row measured for its height in an off-main batch.
    case rowMeasured
    /// A timeline row typeset for drawing in an off-main batch.
    case rowPrepared
    /// A timeline row measured on the main actor during a live resize.
    case rowMeasuredOnMainActor
}

/// The production meter: counts nothing.
nonisolated package struct UnmeteredLayout: LayoutWorkMeter {
    /// The no-op meter.
    package init() {}

    /// Ignores `work`.
    package func record(_ work: LayoutWork) {}
}

/// A meter that keeps a count of each kind of work, for tests and diagnostics.
nonisolated package final class LayoutWorkCounts: LayoutWorkMeter {
    /// The counts so far.
    private let counts = Mutex([LayoutWork: Int]())

    /// No work counted.
    package init() {}

    /// Adds one to `work`'s count.
    package func record(_ work: LayoutWork) {
        counts.withLock { $0[work, default: 0] &+= 1 }
    }

    /// The units of `work` recorded so far.
    package func count(of work: LayoutWork) -> Int {
        counts.withLock { $0[work] ?? 0 }
    }

    /// Every count so far, the kinds never recorded as zero.
    package var snapshot: LayoutWorkSnapshot {
        LayoutWorkSnapshot(counts: counts.withLock { $0 })
    }
}

/// The counts of a `LayoutWorkCounts` at one instant, which subtract to give the work between two instants.
nonisolated package struct LayoutWorkSnapshot: Sendable, Equatable {
    /// The count of each kind recorded at least once.
    private let counts: [LayoutWork: Int]

    /// A snapshot of `counts`.
    init(counts: [LayoutWork: Int]) {
        self.counts = counts
    }

    /// The units of `work`.
    package func count(of work: LayoutWork) -> Int {
        counts[work] ?? 0
    }

    /// The work done since `earlier`.
    package func since(_ earlier: LayoutWorkSnapshot) -> LayoutWorkSnapshot {
        LayoutWorkSnapshot(counts: Dictionary(uniqueKeysWithValues: LayoutWork.allCases.map { ($0, count(of: $0) &- earlier.count(of: $0)) }))
    }
}

/// The meter of the engine call running on this task, bound by the engine's entry points.
nonisolated enum LayoutMetering {
    /// The bound meter; outside an entry point, the no-op one.
    @TaskLocal static var meter: any LayoutWorkMeter = UnmeteredLayout()

    /// Records `work` on the bound meter.
    static func record(_ work: LayoutWork) {
        meter.record(work)
    }
}
