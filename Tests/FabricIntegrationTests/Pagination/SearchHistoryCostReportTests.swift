import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// Where the time of a history fetch goes (`docs/research/search-coverage.md` 2.2): the deep-history account's
/// 3,000-message channel is paged to its start in this process, through the real coordinator, page exchange and
/// pagination controller, into a store with DC's projections and the search index, every projection metered (its
/// statement steps and its time). Then the index's job drains what the inline budget left. The same history is paged raw
/// for the network's own share. The system report (`SearchCoverageReportTests`) measured 29 s for this through an
/// app-role host; the difference is the host's and the rig's.
///
/// A reporting suite (docs/TESTING.md rule 4): `SEARCH-COST` lines on standard output, never a failure on a number. It
/// fails only when the channel is not paged to its start or its messages are not all indexed. Report runs only.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct SearchHistoryCostReportTests {
    @Test
    func historyFetchCostReport() async throws {
        // Arrange
        let account = try await SearchCoverageAccount.prepare(suite: "integration")
        let deep = try #require(account.rooms.first { $0.index == 0 })
        let instance = try await TuwunelInstance.start(account.variant)
        let meter = ProjectionMeter()

        try await NetFixture.with(owned: instance, as: account.manifest.main) { net in
            let parts = try await HistoryParts.make(net: net) { me in
                (HistoryFixture.projections(for: me) + [SearchIndex(ownUser: me, plaintext: NoSearchPlaintext(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 4_000_000_000_000)))])
                    .map { meter.wrap($0) }
            }
            let clock = ContinuousClock()

            // Act
            let syncStart = clock.now
            try await parts.syncer.sync(limit: 20)
            let syncTook = syncStart.duration(to: clock.now)
            let afterSync = meter.reading()

            var demands = 0
            var requests = 0
            var placed = 0
            var reachedStart = false
            let pagingStart = clock.now
            while demands < 200, !reachedStart {
                demands += 1
                guard case .paged(let report) = await parts.controller.paginate(.searchBackfill(deep.room)) else {
                    break
                }
                requests += report.requests
                placed += report.placed
                if case .boundary = report.stop {
                    reachedStart = true
                }
            }
            let pagingTook = pagingStart.duration(to: clock.now)
            let afterPaging = meter.reading()

            let job = SearchIndexJob(plaintext: NoSearchPlaintext(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 4_000_000_000_000)))
            var chunks = 0
            var jobSteps: Int64 = 0
            let drainStart = clock.now
            while chunks < 1_000 {
                let planning = try await parts.readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
                guard case .chunk(let plan) = planning else {
                    break
                }
                let output = try await job.compute(plan)
                let now = parts.time.continuousNow
                jobSteps += try await parts.writer.write(.job(SearchIndexJob.name, .random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
                    txn throws(StoreFailure) in
                    let before = txn.statementSteps
                    _ = try job.commit(output, in: &txn)
                    return txn.statementSteps &- before
                }.value
                chunks += 1
            }
            let drainTook = drainStart.duration(to: clock.now)
            let indexed = try await parts.readers.read { snapshot throws(StoreFailure) in try snapshot.query(IndexedInRoom.count, deep.room.rawValue).first ?? 0 }.value

            let rawStart = clock.now
            var rawRequests = 0
            var from: String?
            repeat {
                var query = ["dir": "b", "limit": "100"]
                if let from {
                    query["from"] = from
                }
                let root = try await net.server.request(
                    RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(deep.room.rawValue)/messages", query: query), as: net.alice
                ).requiring(status: 200..<300, path: "messages").document().root
                rawRequests += 1
                from = try root.member("chunk").elements().isEmpty ? nil : try root.decodeIfPresent(String.self, at: "end")
            } while from != nil && rawRequests < 1_000
            let rawTook = rawStart.duration(to: clock.now)

            // Assert
            #expect(reachedStart, "the channel was paged to its start")
            #expect(indexed == Int64(deep.messages), "every message of the channel is indexed")

            Self.line("first sync (limit 20, 34 rooms): \(syncTook)")
            Self.line("paging \(deep.messages) messages to the start: \(demands) demands, \(requests) requests, \(placed) placed, \(pagingTook)")
            Self.line("raw /messages limit 100, same history: \(rawRequests) requests, \(rawTook)")
            Self.line("index job after paging: \(chunks) chunks, \(jobSteps) statement steps, \(drainTook); indexed \(indexed)")
            for line in afterPaging.minus(afterSync).lines() {
                Self.line("paging, per projection: \(line)")
            }
        }
    }

    /// One report line.
    static func line(_ text: String) {
        FileHandle.standardOutput.write(Data("SEARCH-COST \(text)\n".utf8))
    }
}

/// No decrypted payloads: the measured history is unencrypted.
private struct NoSearchPlaintext: SearchPlaintextSource {
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchPlaintext { .waiting }
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchPlaintext { .waiting }
}

/// The documents of one room with text, counted from `search_coverage`.
private enum IndexedInRoom: StoreQuery {
    /// By room ID.
    case count

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT c.indexed FROM search_coverage AS c JOIN room_ref AS r ON r.room_nid = c.room_nid WHERE r.room_id = ?"
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Each projection's statement steps, runs and time, summed over every transaction that ran it.
final class ProjectionMeter: Sendable {
    /// Per projection name.
    private let totals = Mutex<[String: ProjectionCost]>([:])

    /// `projection`, metered.
    func wrap(_ projection: any Projection) -> any Projection {
        metered(projection)
    }

    /// The opened form of `wrap`.
    private func metered<Inner: Projection>(_ inner: Inner) -> any Projection {
        MeteredProjection(inner: inner, meter: self)
    }

    /// Adds one run.
    func add(_ name: String, steps: Int64, time: Duration) {
        totals.withLock { totals in
            let old = totals[name] ?? ProjectionCost(runs: 0, steps: 0, time: .zero)
            totals[name] = ProjectionCost(runs: old.runs + 1, steps: old.steps + steps, time: old.time + time)
        }
    }

    /// The totals so far.
    func reading() -> MeterReading {
        MeterReading(costs: totals.withLock { $0 })
    }
}

/// One projection's totals.
struct ProjectionCost: Sendable {
    /// Transactions that ran it.
    let runs: Int
    /// Statement steps.
    let steps: Int64
    /// Time inside its `apply`.
    let time: Duration
}

/// The meter at one moment.
struct MeterReading: Sendable {
    /// Per projection name.
    let costs: [String: ProjectionCost]

    /// What was added since `earlier`.
    func minus(_ earlier: MeterReading) -> MeterReading {
        var result: [String: ProjectionCost] = [:]
        for (name, cost) in costs {
            let old = earlier.costs[name] ?? ProjectionCost(runs: 0, steps: 0, time: .zero)
            result[name] = ProjectionCost(runs: cost.runs - old.runs, steps: cost.steps - old.steps, time: cost.time - old.time)
        }
        return MeterReading(costs: result)
    }

    /// One line per projection, the most time first.
    func lines() -> [String] {
        costs.sorted { $0.value.time > $1.value.time }.map { "\($0.key): \($0.value.runs) runs, \($0.value.steps) steps, \($0.value.time)" }
    }
}

/// A projection that forwards to `inner` and records the steps and time of each `apply`.
private struct MeteredProjection<Inner: Projection>: Projection {
    static var name: ProjectionName { Inner.name }
    static var stage: ProjectionStage { Inner.stage }
    static var inputs: Set<InputKind> { Inner.inputs }
    static var output: InputKind { Inner.output }

    /// The measured projection.
    let inner: Inner
    /// Where its runs are added.
    let meter: ProjectionMeter

    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let clock = ContinuousClock()
        let start = clock.now
        let before = txn.statementSteps
        try inner.apply(dirty, in: &txn)
        meter.add(Inner.name.rawValue, steps: txn.statementSteps &- before, time: start.duration(to: clock.now))
    }

    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        try inner.rebuild(scope, in: &txn)
    }

    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        try inner.digest(scope, from: snapshot)
    }

    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        try inner.storedDigest(scope, in: snapshot)
    }
}
