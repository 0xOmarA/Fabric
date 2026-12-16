import FabricCore
import FabricStore
import FabricSync
import FabricTestTime

/// One random interleaving of server growth, sync responses, pages into random gaps, `/context` islands and
/// sync responses racing a permalink, applied to the store and to the reference model in one transaction,
/// then every gap of main filled to the start.
///
/// After every operation the store's shape must equal the model's and satisfy the ground-truth invariants;
/// after every sync every event of its batch must be in main (R2-INTEGRITY-01); at the end main must be
/// the server's history from its start, once each, with nothing older left in an island.
///
/// A run also reports the `MergeFeature`s it reached, read from the operations it drew and the `MergeReport`s the
/// merges returned, so a corpus of seeds can prove which of the merge's paths it exercises.
struct MergeScenario {
    /// The operation mix.
    let mix: ScenarioMix
    /// The seed.
    let seed: UInt64
    /// The number of random operations.
    let operations: Int

    /// Runs the scenario in a room of its own and returns every discrepancy found with the features reached.
    func run(_ txn: inout WriteTransaction) throws(StoreFailure) -> ScenarioRun {
        var state = try ScenarioState(seed: seed, mix: mix, txn: &txn)
        for step in 0..<operations {
            let operation = state.nextOperation()
            try state.perform(operation, &txn)
            let failures = try state.check(after: "step \(step) \(operation)", &txn)
            guard failures.isEmpty else {
                return ScenarioRun(failures: failures, features: state.features)
            }
        }
        let failures = try state.fillMain(&txn)
        return ScenarioRun(failures: failures, features: state.features)
    }
}

/// What one scenario found and reached.
struct ScenarioRun: Sendable {
    /// Every discrepancy, empty when the store followed the model and the ground truth throughout.
    let failures: [String]
    /// The merge features the scenario exercised.
    let features: Set<MergeFeature>
}

/// A path of `TimelineMerge.apply` a corpus of seeds must reach: one kind of merge the scenario made, and one thing
/// its `MergeReport` shows.
struct MergeFeature: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The kind of merge.
    let step: MergeStep
    /// What the report showed.
    let signal: MergeSignal

    /// `step.signal`.
    var description: String {
        "\(step.rawValue).\(signal.rawValue)"
    }

    /// By description.
    static func < (lhs: MergeFeature, rhs: MergeFeature) -> Bool {
        lhs.description < rhs.description
    }

    /// The features of one merge of kind `step` with `report`; a merge whose report shows nothing is `placedNothing`.
    static func of(_ report: MergeReport, step: MergeStep) -> Set<MergeFeature> {
        let routes = Set(report.placedInMain.map(\.route))
        let gapRoutes = Set(report.gapsPlaced.map(\.route))
        let shown: [MergeSignal?] = [
            routes.contains(.inserted) ? .insertedInMain : nil,
            routes.contains(.foldedFromIsland) ? .foldedFromIsland : nil,
            report.placedInIslands.isEmpty ? nil : .placedInIsland,
            gapRoutes.contains(.created) ? .gapCreated : nil,
            gapRoutes.contains(.foldedFromIsland) ? .gapFoldedFromIsland : nil,
            report.gapsClosed.isEmpty ? nil : .gapClosed,
            report.gapsCoalesced.isEmpty ? nil : .gapsCoalesced,
            report.boundariesPlaced.isEmpty ? nil : .boundaryPlaced,
            report.liveEnd == .unchanged ? nil : (report.liveEnd.isContinued ? .liveEndContinued : .liveEndBroken),
        ]
        let signals = shown.compactMap(\.self)
        return Set((signals.isEmpty ? [.placedNothing] : signals).map { MergeFeature(step: step, signal: $0) })
    }
}

/// The kinds of merge a scenario makes.
enum MergeStep: String, CaseIterable, Sendable {
    /// A sync response whose `limited` flag was left alone.
    case syncUnfaulted
    /// A sync response whose `limited: true` was rewritten to `false`.
    case syncRewrittenFalse
    /// A sync response without its `limited` field.
    case syncStripped
    /// A backward page that repeats none of the events past its token.
    case backwardPage
    /// A backward page that repeats events the store already holds.
    case overlappingBackwardPage
    /// A forward page.
    case forwardPage
    /// A `/context` response.
    case context
    /// The `/context` response of a permalink opened while a sync response was in flight.
    case racingContext
    /// The sync response applied after that permalink.
    case racingSync
    /// The first page of filling main at the end.
    case firstFillPage
    /// A later page of filling main at the end.
    case laterFillPage
}

/// What a merge's report shows.
enum MergeSignal: String, CaseIterable, Sendable {
    /// An event inserted into main from the batch.
    case insertedInMain
    /// An event moved into main with an island the batch joined to it.
    case foldedFromIsland
    /// An event placed in an island.
    case placedInIsland
    /// A new gap row.
    case gapCreated
    /// An island's gap that moved into main with its island.
    case gapFoldedFromIsland
    /// A gap the batch proved closed.
    case gapClosed
    /// Two adjacent gaps coalesced.
    case gapsCoalesced
    /// A boundary placed.
    case boundaryPlaced
    /// The batch was proven to continue the live end.
    case liveEndContinued
    /// The batch broke the live end.
    case liveEndBroken
    /// Nothing changed: every event of the batch was already placed.
    case placedNothing
}

/// Whether a live-end change continued the live end.
extension LiveEndChange {
    /// `true` for `continued`.
    var isContinued: Bool {
        if case .continued = self { true } else { false }
    }
}

/// Which operations a scenario favours.
enum ScenarioMix: Sendable {
    /// Every operation.
    case mixed
    /// Mostly `/context` islands and sync responses that overlap or race them.
    case islandHeavy
}

/// One random operation.
enum ScenarioOperation: CustomStringConvertible {
    /// New events on the server.
    case grow(Int)
    /// A sync response with this limit and fault.
    case sync(limit: Int, fault: LimitedFault)
    /// A page into the gap at this shape position.
    case page(sequence: Int, index: Int, size: Int, overlap: Int, preferForward: Bool)
    /// A `/context` response.
    case context(focus: Int, before: Int, after: Int)
    /// A sync response built, then new events and a permalink to one of them, then the response applied.
    case racingPermalink(limit: Int, grow: Int, back: Int)

    /// A short name for failure messages.
    var description: String {
        switch self {
        case .grow(let count): "grow(\(count))"
        case .sync(let limit, let fault): "sync(limit \(limit), \(fault))"
        case .page(let sequence, let index, let size, let overlap, let forward): "page(\(sequence):\(index), \(size), overlap \(overlap), \(forward ? "f" : "b"))"
        case .context(let focus, let before, let after): "context(e\(focus), -\(before), +\(after))"
        case .racingPermalink(let limit, let grow, let back): "racingPermalink(limit \(limit), +\(grow), back \(back))"
        }
    }
}

/// The mutable state of a running scenario.
private struct ScenarioState {
    /// The scripted server.
    var server: ServerRoom
    /// The reference model.
    var model = ReferenceModel()
    /// The random source.
    var random: SplitMix64
    /// The operation mix.
    let mix: ScenarioMix
    /// The client's sync position.
    var syncPosition: Int?
    /// The batch events of the last sync, which must be in main.
    var lastSyncEvents: [Int] = []
    /// The features reached so far.
    var features: Set<MergeFeature> = []

    /// The stream epoch every request belongs to.
    static let epoch: Int64 = 1

    /// A room seeded from the scenario's seed.
    init(seed: UInt64, mix: ScenarioMix, txn: inout WriteTransaction) throws(StoreFailure) {
        random = SplitMix64(seed: seed)
        self.mix = mix
        server = try Fixture.make { try ServerRoom(tag: "s\(seed)", head: 1 + Int(seed % 7)) }
        try TimelineFixture.createRoom(server.room, &txn)
    }

    /// The next operation.
    mutating func nextOperation() -> ScenarioOperation {
        let roll = random.below(100)
        let sizes = (page: 1 + random.below(8), limit: [3, 5, 10][random.below(3)])
        switch (mix, roll) {
        case (.mixed, 0..<20), (.islandHeavy, 0..<15):
            return .grow(1 + random.below(12))
        case (.mixed, 20..<45), (.islandHeavy, 15..<40):
            let fault = random.chance(25) ? [LimitedFault.rewrittenFalse, .stripped][random.below(2)] : .none
            return .sync(limit: sizes.limit, fault: fault)
        case (.mixed, 45..<80), (.islandHeavy, 40..<55):
            return .page(sequence: random.below(3), index: random.below(64), size: sizes.page, overlap: random.chance(20) ? 1 + random.below(3) : 0,
                         preferForward: random.chance(30))
        case (.mixed, 80..<93), (.islandHeavy, 55..<80):
            return .context(focus: random.below(max(server.head, 1)), before: random.below(5), after: random.below(5))
        case (.mixed, _), (.islandHeavy, _):
            return .racingPermalink(limit: sizes.limit, grow: 1 + random.below(4), back: random.below(6))
        }
    }

    /// Applies an operation to the server, the store and the model.
    mutating func perform(_ operation: ScenarioOperation, _ txn: inout WriteTransaction) throws(StoreFailure) {
        lastSyncEvents = []
        switch operation {
        case .grow(let count):
            server.head += count
        case .sync(let limit, let fault):
            let response = try Fixture.make { try server.sync(since: syncPosition, limit: limit, epoch: Self.epoch, fault: fault) }
            try applySync(response, step: Self.step(of: fault), &txn)
        case .page(let sequence, let index, let size, let overlap, let preferForward):
            try page(sequence: sequence, index: index, size: size, overlap: overlap, preferForward: preferForward, &txn)
        case .context(let focus, let before, let after):
            let response = try Fixture.make { try server.context(around: focus, before: before, after: after) }
            try applyContext(response, step: .context, &txn)
        case .racingPermalink(let limit, let grow, let back):
            let response = try Fixture.make { try server.sync(since: syncPosition, limit: limit, epoch: Self.epoch) }
            server.head += grow
            let focus = max(0, server.head - 1 - back)
            let context = try Fixture.make { try server.context(around: focus, before: 3, after: 3) }
            try applyContext(context, step: .racingContext, &txn)
            try applySync(response, step: .racingSync, &txn)
        }
    }

    /// The merge step of a sync with `fault`.
    private static func step(of fault: LimitedFault) -> MergeStep {
        switch fault {
        case .none: .syncUnfaulted
        case .rewrittenFalse: .syncRewrittenFalse
        case .stripped: .syncStripped
        }
    }

    /// Applies a sync response as merge `step`.
    private mutating func applySync(_ response: SyncResponse, step: MergeStep, _ txn: inout WriteTransaction) throws(StoreFailure) {
        features.formUnion(MergeFeature.of(try TimelineFixture.applySync(response, &txn), step: step))
        model.sync(response.indexes, edges: response.edges, prevBatch: response.indexes.first ?? syncPosition ?? 0, since: syncPosition)
        syncPosition = response.nextBatch
        lastSyncEvents = response.indexes
    }

    /// Applies a context response as merge `step`.
    private mutating func applyContext(_ response: ContextResponse, step: MergeStep, _ txn: inout WriteTransaction) throws(StoreFailure) {
        features.formUnion(MergeFeature.of(try TimelineFixture.applyContext(response, &txn), step: step))
        model.context(response.indexes, start: response.edges.start.flatMap { ServerRoom.position(of: $0.rawValue) },
                      end: response.edges.end.flatMap { ServerRoom.position(of: $0.rawValue) })
    }

    /// Pages into the gap nearest the drawn position, if the room has a gap.
    private mutating func page(
        sequence: Int, index: Int, size: Int, overlap: Int, preferForward: Bool, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let gaps = try ShapeReader.read(server.room, tag: server.tag, txn).gaps
        guard !gaps.isEmpty else {
            return
        }
        let chosen = gaps[(sequence * 64 + index) % gaps.count]
        try page(chosen, size: size, overlap: overlap, preferForward: preferForward, fill: nil, &txn)
    }

    /// Pages into one gap, backward from its backward token unless the forward direction is preferred and
    /// possible; `fill` numbers the page of the final fill, `nil` for a page the scenario drew.
    private mutating func page(_ stored: StoredGap, size: Int, overlap: Int, preferForward: Bool, fill: Int?, _ txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let tag = model.gapTag(sequence: stored.sequence, index: stored.index) else {
            throw Fixture.failure("model has no gap at \(stored.sequence):\(stored.index)")
        }
        let direction: PaginationDirection =
            switch (stored.gap.backward, stored.gap.forward, preferForward) {
            case (.some, .some, true), (.none, .some, _): .forward
            case (.some, _, _), (.none, .none, _): .backward
            }
        let response: PageResponse =
            switch direction {
            case .backward:
                // Every other page size gives the page holding the room's creation an `end`, as tuwunel and Synapse do.
                try Fixture.make {
                    try server.backwardPage(from: stored.gap.backward ?? 0, to: stored.gap.forward, size: size, overlap: overlap, endWithCreation: size % 2 == 0)
                }
            case .forward:
                try Fixture.make { try server.forwardPage(from: stored.gap.forward ?? 0, to: stored.gap.backward, size: size) }
            }
        let step: MergeStep =
            switch (fill, direction, overlap > 0) {
            case (.some(0), _, _): .firstFillPage
            case (.some, _, _): .laterFillPage
            case (.none, .forward, _): .forwardPage
            case (.none, .backward, true): .overlappingBackwardPage
            case (.none, .backward, false): .backwardPage
            }
        features.formUnion(MergeFeature.of(try TimelineFixture.applyPage(response, into: stored.id, direction, &txn), step: step))
        guard case .paginationResponse(let end, let bound) = response.evidence else {
            return
        }
        model.page(response.indexes, gapTag: tag, direction: direction, end: end.flatMap { ServerRoom.position(of: $0.rawValue) }, bound: bound)
    }

    /// The discrepancies after an operation.
    mutating func check(after label: String, _ txn: inout WriteTransaction) throws(StoreFailure) -> [String] {
        let stored = try ShapeReader.read(server.room, tag: server.tag, txn).shape
        var failures: [String] = []
        if stored != model.shape {
            failures.append("\(label): store\n\(stored)\nmodel\n\(model.shape)")
        }
        failures += GroundTruth.violations(of: stored).map { "\(label): \($0)\n\(stored)" }
        let main = Set(stored.main.compactMap(\.event))
        if !lastSyncEvents.allSatisfy(main.contains) {
            failures.append("\(label): a sync batch event is not in main\n\(stored)")
        }
        if try ShapeReader.liveGapSeq(server.room, txn) != model.gapSeq {
            failures.append("\(label): live_gap_seq differs from the model's \(model.gapSeq)")
        }
        return failures
    }

    /// Fills every gap of main, then checks that main is the server's history from its start.
    mutating func fillMain(_ txn: inout WriteTransaction) throws(StoreFailure) -> [String] {
        for round in 0..<400 {
            let stored = try ShapeReader.read(server.room, tag: server.tag, txn)
            guard let gap = stored.gaps.first(where: { $0.sequence == 0 && stored.shape.sequences.first?.role == .main }) else {
                break
            }
            try page(gap, size: 7, overlap: 0, preferForward: false, fill: round, &txn)
            let failures = try check(after: "fill \(round)", &txn)
            guard failures.isEmpty else {
                return failures
            }
        }
        let shape = try ShapeReader.read(server.room, tag: server.tag, txn).shape
        let newest = shape.main.compactMap(\.event).last ?? -1
        let expected: [ShapeItem] = newest < 0 ? [] : [.boundary(.roomStart)] + (0...newest).map(ShapeItem.event)
        var failures: [String] = []
        if shape.main != expected {
            failures.append("after filling, main is not the history from the start\n\(shape)")
        }
        if shape.islands.flatMap({ $0.compactMap(\.event) }).contains(where: { $0 <= newest }) {
            failures.append("after filling, an island holds history main covers\n\(shape)")
        }
        return failures
    }
}

/// Fixture helpers inside a transaction body, whose only failure type is `StoreFailure`.
enum Fixture {
    /// Runs a fixture constructor, mapping its failure to a store failure.
    static func make<Value>(_ body: () throws -> Value) throws(StoreFailure) -> Value {
        do {
            return try body()
        } catch {
            throw failure("fixture: \(error)")
        }
    }

    /// A fixture failure.
    static func failure(_ detail: String) -> StoreFailure {
        .constraint(ConstraintName(kind: .storeInvariant, detail: detail))
    }
}
