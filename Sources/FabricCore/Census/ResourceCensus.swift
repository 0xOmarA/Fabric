internal import Synchronization

/// The live resources of one composition (backbone 6.4, Law 20; CR-W13-27): its tracked tasks, its live counters and its
/// held-byte meters, and beside them the run tallies a test records keyed work in (`tally(_:)`, CR-W13-145). Leak and
/// growth checks compare two snapshots and assert an exact difference after N operations or N simulated hours (owner
/// decision 18), never a footprint, heap or slope reading.
///
/// It is an instance the composition root builds and injects (`RuntimeEnvironment.resources`), never a global, so
/// parallel in-process tests each count only their own objects. The live task count comes from the `Activity` it is
/// built over: the one of the composition's `TimeSource`. Production builds it over an untracked activity, which counts
/// no tasks, and still counts every counter and meter, so a capability test runs the shipped code.
///
/// ```swift
/// let before = census.snapshot()
/// for _ in 0..<100 { try await runtime.handOver() }
/// #expect(try census.snapshot().difference(from: before).isEmpty)
/// ```
package final class ResourceCensus: Sendable {
    /// The tracked tasks counted as `CensusMeasure.liveTasks`.
    package let activity: Activity
    /// Tells this census's snapshots from another's.
    private let identity: UInt64
    /// The counters and meters made so far, by name.
    private let registry = Mutex(CensusRegistry())
    /// The last identity handed out: a sequence for telling censuses apart, not a resource count.
    private static let identities = Atomic<UInt64>(0)

    /// An empty census whose live task count is `activity`'s; pass the composition's `TimeSource.activity`.
    package init(activity: Activity) {
        self.activity = activity
        self.identity = Self.identities.wrappingAdd(1, ordering: .relaxed).newValue
    }

    /// A census of its own for an object built outside a composition (a bench, a fixture, a one-off inspection, a
    /// caller that has no `RuntimeEnvironment`): the object still counts, so its code path is the shipped one, but no
    /// one reads this census. Every object a composition builds is given the composition's census instead (backbone
    /// 6.4, CR-W13-70), which is why the counted types take it as a parameter whose default is this.
    package static func standalone() -> ResourceCensus {
        ResourceCensus(activity: .untracked)
    }

    /// The counter named `name`, made at the first call: every site that names the same resource shares one count.
    package func counter(_ name: CensusName) -> LiveCounter {
        registry.withLock { registry in
            if let existing = registry.counters[name] {
                return existing
            }
            let made = LiveCounter(name: name)
            registry.counters[name] = made
            return made
        }
    }

    /// The held-byte meter named `name`, made at the first call: every site that names the same buffer shares one meter.
    package func heldBytes(_ name: CensusName) -> HeldBytes {
        registry.withLock { registry in
            if let existing = registry.meters[name] {
                return existing
            }
            let made = HeldBytes(name: name)
            registry.meters[name] = made
            return made
        }
    }

    /// The run tally named `name`, made at the first call: every site that names the same kind of work shares one tally.
    /// It records only between a test's `RunTally.start()` and `stop()`, and is never part of a snapshot, so a leak check
    /// is unchanged by it (CR-W13-145).
    package func tally(_ name: CensusName) -> RunTally {
        registry.withLock { registry in
            if let existing = registry.tallies[name] {
                return existing
            }
            let made = RunTally(name: name)
            registry.tallies[name] = made
            return made
        }
    }

    /// Every count now. Each counter is read on its own, so the snapshot is exact once the work it counts has settled
    /// (after `quiescent()`, or after the operations under test returned).
    package func snapshot() -> CensusSnapshot {
        let listed = registry.withLock { CensusRegistry(counters: $0.counters, meters: $0.meters, tallies: [:]) }
        var counts: [CensusMeasure: Int] = [:]
        var peaks: [CensusName: Int] = [:]
        if let tasks = activity.snapshot {
            counts[.liveTasks] = tasks.live
        }
        for (name, counter) in listed.counters {
            counts[.live(name)] = counter.current
            counts[.liveImbalances(name)] = counter.imbalances
        }
        for (name, meter) in listed.meters {
            let reading = meter.reading
            counts[.heldBytes(name)] = reading.current
            counts[.heldImbalances(name)] = reading.imbalances
            peaks[name] = reading.peak
        }
        return CensusSnapshot(census: identity, counts: counts, peaks: peaks)
    }
}

/// The name of one counter or meter (backbone 6.4): a dotted literal such as `sqlite.connections`. It is a
/// `StaticString`, so a name never carries user data and is logged `.public`.
package struct CensusName: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The name's text.
    package let text: String

    /// The name written at the counting site.
    package init(_ name: StaticString) {
        self.text = name.description
    }

    /// Orders by text, so differences list in a stable order.
    package static func < (lhs: CensusName, rhs: CensusName) -> Bool { lhs.text < rhs.text }

    /// The text.
    package var description: String { text }
}

/// One count a snapshot holds (backbone 6.4). Peaks are not measures: a high-water mark is read on its own
/// (`CensusSnapshot.peak(of:)`) and never makes a difference non-empty.
package enum CensusMeasure: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// Tracked tasks that exist, busy or parked; present only when the census's activity is tracked.
    case liveTasks
    /// The objects a counter counts as live.
    case live(CensusName)
    /// The closes of a counter that found nothing open.
    case liveImbalances(CensusName)
    /// The bytes a meter holds.
    case heldBytes(CensusName)
    /// A meter's negative amounts, overflowing holds and over-releases.
    case heldImbalances(CensusName)

    /// Orders tasks first, then by name, then counts before their imbalances.
    package static func < (lhs: CensusMeasure, rhs: CensusMeasure) -> Bool {
        switch (lhs.name, rhs.name) {
        case (nil, nil): false
        case (nil, _): true
        case (_, nil): false
        case (let left?, let right?): left == right ? lhs.rank < rhs.rank : left < right
        }
    }

    /// Reads as `live(sqlite.connections)`.
    package var description: String {
        switch self {
        case .liveTasks: "liveTasks"
        case .live(let name): "live(\(name))"
        case .liveImbalances(let name): "liveImbalances(\(name))"
        case .heldBytes(let name): "heldBytes(\(name))"
        case .heldImbalances(let name): "heldImbalances(\(name))"
        }
    }

    /// The counter or meter measured; none for the task count.
    private var name: CensusName? {
        switch self {
        case .liveTasks: nil
        case .live(let name), .liveImbalances(let name), .heldBytes(let name), .heldImbalances(let name): name
        }
    }

    /// The order of measures with the same name.
    private var rank: Int {
        switch self {
        case .liveTasks: 0
        case .live: 1
        case .liveImbalances: 2
        case .heldBytes: 3
        case .heldImbalances: 4
        }
    }
}

/// Every count of one `ResourceCensus` at one moment (backbone 6.4).
package struct CensusSnapshot: Sendable, Equatable {
    /// The census that took it.
    private let census: UInt64
    /// Every measure of every counter and meter made so far, and the live tasks when they are tracked.
    package let counts: [CensusMeasure: Int]
    /// The high-water mark of each meter.
    package let peaks: [CensusName: Int]

    /// A snapshot of `census`.
    init(census: UInt64, counts: [CensusMeasure: Int], peaks: [CensusName: Int]) {
        self.census = census
        self.counts = counts
        self.peaks = peaks
    }

    /// The live tracked tasks, or `uncounted` when the census's activity is untracked.
    package var liveTasks: LiveTaskCount {
        counts[.liveTasks].map(LiveTaskCount.counted) ?? .uncounted
    }

    /// The count of `measure`: zero for a counter or meter no site has made yet, as for one that holds nothing.
    package subscript(measure: CensusMeasure) -> Int {
        counts[measure] ?? 0
    }

    /// The high-water mark of the meter named `name`: zero for one no site has made yet.
    package func peak(of name: CensusName) -> Int {
        peaks[name] ?? 0
    }

    /// Every measure that moved since `earlier`, in `CensusMeasure` order. A counter or meter made in between counts as
    /// zero in `earlier`. Throws `differentCensus` when `earlier` was taken by another census, whose counts say nothing
    /// about this one's.
    package func difference(from earlier: CensusSnapshot) throws(CensusError) -> CensusDifference {
        guard census == earlier.census else {
            throw .differentCensus
        }
        let measures = Set(counts.keys).union(earlier.counts.keys).sorted()
        let moves = measures.compactMap { measure -> CensusMove? in
            let before = earlier[measure]
            let after = self[measure]
            return before == after ? nil : CensusMove(measure: measure, before: before, after: after)
        }
        return CensusDifference(moves: moves)
    }
}

/// The live tracked tasks of a snapshot (backbone 3.7, 6.4).
package enum LiveTaskCount: Sendable, Equatable {
    /// The census's activity is untracked (production): no task is counted.
    case uncounted
    /// This many tracked tasks exist, busy or parked.
    case counted(Int)
}

/// What moved between two snapshots of one census (backbone 6.4): empty when nothing was left behind.
package struct CensusDifference: Sendable, Equatable, CustomStringConvertible {
    /// Each measure that moved, in `CensusMeasure` order.
    package let moves: [CensusMove]

    /// Nothing moved.
    package var isEmpty: Bool { moves.isEmpty }

    /// One line per move, for a failing expectation's message.
    package var description: String {
        moves.isEmpty ? "no change" : moves.map(\.description).joined(separator: "; ")
    }
}

/// One measure that moved between two snapshots (backbone 6.4).
package struct CensusMove: Sendable, Equatable, CustomStringConvertible {
    /// What moved.
    package let measure: CensusMeasure
    /// Its count in the earlier snapshot.
    package let before: Int
    /// Its count in the later snapshot.
    package let after: Int

    /// A move of `measure` from `before` to `after`: what a difference lists, and what a test expects it to list.
    package init(measure: CensusMeasure, before: Int, after: Int) {
        self.measure = measure
        self.before = before
        self.after = after
    }

    /// Reads as `live(sqlite.connections) 3 -> 5`.
    package var description: String { "\(measure) \(before) -> \(after)" }
}

/// Why two snapshots cannot be compared.
package enum CensusError: Error, Sendable, Equatable {
    /// The snapshots come from two censuses, so their counts are of different objects.
    case differentCensus
}

/// The counters, meters and tallies of one census by name.
private struct CensusRegistry {
    /// The live counters.
    var counters: [CensusName: LiveCounter] = [:]
    /// The held-byte meters.
    var meters: [CensusName: HeldBytes] = [:]
    /// The run tallies, which a snapshot never lists.
    var tallies: [CensusName: RunTally] = [:]
}
