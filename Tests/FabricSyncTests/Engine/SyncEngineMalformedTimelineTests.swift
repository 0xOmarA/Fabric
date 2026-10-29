import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// PN-S15 at the sync engine (backbone 7.1, 8.2; DC 6.4 "Item isolation"): malformed timeline events never fail their
/// batch or room, and the unit that held them, once committed, reports them once, to the observer and as one `error`
/// line counting them by disposition and reason with the trace of the request whose response held them (backbone
/// 7.4). The engine's log sink records the lines here, so the tests assert the exact lines their own engine wrote
/// instead of reading the process's unified log back.
@Suite(.scratchDirectory)
struct SyncEngineMalformedTimelineTests {
    /// A batch holds three good messages, two events whose content is not an object (identity readable: kept inert)
    /// and one with no `event_id` (no slot: dropped): the good and the inert events are stored, and the one committed
    /// unit reports once, two kept and one dropped by reason, with the skeleton request's trace.
    @Test func malformedTimelineEventsReachTheObserverOncePerCommittedUnit() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.malformedBatch()))
        let recorder = MalformedRecorder()
        let ids = try (Self.good + Self.inert).map { try EventId($0) }

        // Act
        try await local.apply(through: "s1", observer: recorder, log: recorder.sink)
        let stored = try await local.read { snapshot throws(StoreFailure) in
            try ids.filter { id throws(StoreFailure) in
                guard case .interned = try snapshot.lookup(id) else {
                    return false
                }
                return true
            }
        }
        let traces = local.server.requests.map(\.trace)

        // Assert
        #expect(stored == ids)
        #expect(traces.count == 2)
        #expect(recorder.reports == traces.prefix(1).map(Self.expectedReport))
        #expect(recorder.lines == traces.prefix(1).map(Self.expectedLine))
    }

    /// The unit holding the malformed events fails in its first attempt after its body ran (a projection's I/O
    /// failure rolls the transaction back), and the engine requests and applies the response again after its storage
    /// backoff: one report and one line, for the second request, whose unit committed, none for the attempt that
    /// rolled back.
    @Test func malformedTimelineOfAUnitThatRolledBackIsReportedOnlyForTheCommittedAttempt() async throws {
        // Arrange
        let probe = FirstSyncCommitFailure()
        let local = try await LocalEngine.make(probes: [probe])
        local.server.answer(since: nil, with: .body(Self.malformedBatch()))
        let recorder = MalformedRecorder()

        // Act
        try await local.apply(through: "s1", observer: recorder, log: recorder.sink, sleeps: .wake)
        let requests = local.server.requests

        // Assert
        #expect(probe.failed == 1)
        #expect(requests.map(\.since?.rawValue) == [nil, nil, "s1"])
        #expect(recorder.reports == [Self.expectedReport(trace: requests[1].trace)])
        #expect(recorder.lines == [Self.expectedLine(trace: requests[1].trace)])
    }

    /// A bootstrap chunk delivers the malformed batch's room: the chunk's unit, once committed, reports the same
    /// counts once, with the trace of the chunk's request.
    @Test func malformedTimelineOfABootstrapChunkReachesTheObserverOnce() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = SyntheticSync.baseState(room: Self.room, creator: Self.me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: Self.me)]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [])])))
        try await local.apply(through: "s1")
        local.server.answerChunk(of: Self.room, with: Self.malformedRoom())
        let recorder = MalformedRecorder()

        // Act
        let report = try await BootstrapJob(parts: local.parts(observer: recorder, log: recorder.sink), stop: SyncStopSwitch()).drain()
        let traces = local.server.chunkTraces

        // Assert
        #expect(report.rooms == 1)
        #expect(traces.count == 1)
        #expect(recorder.reports == traces.map(Self.expectedReport))
        #expect(recorder.lines == traces.map(Self.expectedLine))
    }

    /// The good messages of the batch.
    private static let good = ["$good-1", "$good-2", "$good-3"]
    /// The malformed messages whose identity reads.
    private static let inert = ["$inert-1", "$inert-2"]

    /// The room of the batch.
    private static let room = "!malformed:example.org"
    /// The account's user.
    private static let me = LocalEngine.me.rawValue

    /// A skeleton response to `nil` whose one joined room is `malformedRoom()`.
    private static func malformedBatch() -> [UInt8] {
        SyntheticSync.response(nextBatch: "s1", joined: [malformedRoom()])
    }

    /// The joined room whose timeline holds the good messages, the two inert ones and one with no `event_id`.
    private static func malformedRoom() -> String {
        let timeline =
            [SyntheticSync.message(good[0], sender: me, body: "one")]
            + inert.map { #"{"event_id":"\#($0)","type":"m.room.message","sender":"\#(me)","origin_server_ts":2000,"content":"not an object"}"# }
            + [#"{"type":"m.room.message","sender":"\#(me)","origin_server_ts":2000,"content":{"msgtype":"m.text","body":"no id"}}"#]
            + [SyntheticSync.message(good[1], sender: me, body: "two"), SyntheticSync.message(good[2], sender: me, body: "three")]
        return SyntheticSync.room(
            room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)],
            timeline: timeline)
    }

    /// The report of the batch's unit when the response to the request traced `trace` commits.
    private static func expectedReport(trace: TraceID) -> MalformedReport {
        MalformedReport(keptInert: 2, dropped: 1, reasons: [.missingKey: 1, .typeMismatch: 2], trace: trace)
    }

    /// The line the batch's unit writes when the response to the request traced `trace` commits.
    private static func expectedLine(trace: TraceID) -> String {
        "malformed timeline events: 2 kept inert, 1 dropped (missingKey=1 typeMismatch=2), trace \(trace)"
    }
}

/// One `malformedTimeline` report, by its counts.
private struct MalformedReport: Sendable, Equatable {
    /// Items kept inert.
    let keptInert: Int
    /// Items dropped.
    let dropped: Int
    /// The count of each reason.
    let reasons: [MalformedItemReason: Int]
    /// The trace of the request whose response held them.
    let trace: TraceID
}

/// Records the engine's malformed-timeline reports and the lines of its log sink, in order.
private final class MalformedRecorder: SyncObserver {
    /// The reports and lines so far.
    private let recorded = Mutex<MalformedRecord>(MalformedRecord())

    /// An empty record.
    init() {}

    /// A log sink appending each line's text to the record.
    var sink: SyncLogSink {
        SyncLogSink { [self] line in record(line: line.text) }
    }

    /// Appends a sink's line.
    private func record(line: String) {
        recorded.withLock { $0.lines.append(line) }
    }

    /// The reports so far.
    var reports: [MalformedReport] {
        recorded.withLock { $0.reports }
    }

    /// The lines so far.
    var lines: [String] {
        recorded.withLock { $0.lines }
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Ignored.
    func progressed(_ progress: SyncProgress) {}

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}

    /// Records the report.
    func malformedTimeline(_ items: MalformedTimelineItems, trace: TraceID) {
        let report = MalformedReport(keptInert: items.keptInert, dropped: items.dropped, reasons: items.reasons, trace: trace)
        recorded.withLock { $0.reports.append(report) }
    }
}

/// What a `MalformedRecorder` holds.
private struct MalformedRecord: Sendable {
    /// The observer's reports.
    var reports: [MalformedReport] = []
    /// The sink's lines.
    var lines: [String] = []
}

/// A projection over the timeline that fails the first sync batch transaction it runs in with an I/O failure, which
/// rolls the whole transaction back after the applier's body ran (backbone 2.7); every later transaction passes.
private final class FirstSyncCommitFailure: Projection {
    /// `FirstSyncCommitFailure`.
    static let name = ProjectionName("FirstSyncCommitFailure")
    /// The last stage, so the applier's body and every earlier projection ran before it fails.
    static let stage = ProjectionStage.deferredMarks
    /// The timeline, which the malformed batch's room writes.
    static let inputs: Set<InputKind> = [.timeline]
    /// Search coverage, which nothing else in these fixtures produces or reads.
    static let output = InputKind.searchCoverage

    /// How many transactions it failed.
    private let failures = Mutex(0)

    /// A probe that has failed nothing yet.
    init() {}

    /// How many transactions it failed.
    var failed: Int {
        failures.withLock { $0 }
    }

    /// Fails the first sync batch transaction it runs in.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .syncBatch = txn.origin else {
            return
        }
        let first = failures.withLock { count in
            guard count == 0 else {
                return false
            }
            count = 1
            return true
        }
        if first {
            throw .io(code: 10)
        }
    }

    /// Nothing is derived.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}
