import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import OSLog
import Synchronization
import Testing

/// PN-S15 at the sync engine (backbone 7.1, 8.2; DC 6.4 "Item isolation"): malformed timeline events never fail their
/// batch or room, and the unit that held them writes one `error` line counting them, so the owner's log shows a server
/// sending broken events. The line is written once the unit committed and carries the request's trace (backbone 7.4),
/// so these tests read only the lines of their own engine's requests from the process log, which every test of the
/// process shares. The system variant (`PushRuleSystemTests.malformedEventDoesNotDropOthersInItsBatch`) runs
/// the same through tuwunel and the fault proxy and reads the host's log with `log show`.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SyncEngineMalformedEventTests {
    /// A batch holds three good messages, two events whose content is not an object (identity readable: kept inert)
    /// and one with no `event_id` (no slot: dropped): the good and the inert events are stored, and this engine's
    /// requests have one `error` line on the sync category counting two kept, one dropped, by reason, carrying the
    /// trace of the request whose response held them.
    @Test func malformedTimelineEventsAreCountedInOneErrorLineAndOthersApply() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.malformedBatch()))
        let start = Date().addingTimeInterval(-1)
        let ids = try (Self.good + Self.inert).map { try EventId($0) }

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let stored = try await local.read { snapshot throws(StoreFailure) in
            try ids.filter { id throws(StoreFailure) in
                guard case .interned = try snapshot.lookup(id) else {
                    return false
                }
                return true
            }
        }
        let requests = local.server.requests
        let lines = try Self.malformedLines(since: start, of: requests.map(\.trace))

        // Assert
        #expect(stored == ids)
        #expect(lines == requests.prefix(1).map { Self.expectedLine(trace: $0.trace) })
    }

    /// The unit holding the malformed events fails in its first attempt after its body ran (a projection's I/O
    /// failure rolls the transaction back), and the engine requests and applies the response again: the log holds one
    /// line, for the request whose unit committed, none for the attempt that rolled back.
    @Test func malformedTimelineLineIsWrittenOnceWhenTheUnitsFirstAttemptRollsBack() async throws {
        // Arrange
        let probe = FirstSyncCommitFailure()
        let local = try await LocalEngine.make(probes: [probe])
        local.server.answer(since: nil, with: .body(Self.malformedBatch()))
        let clock = ImmediateClock()
        let start = Date().addingTimeInterval(-1)

        // Act
        try await local.sync(time: clock.timeSource) { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let requests = local.server.requests
        let lines = try Self.malformedLines(since: start, of: requests.map(\.trace))

        // Assert
        #expect(probe.failed == 1)
        #expect(lines == requests.filter { $0.since == nil }.suffix(1).map { Self.expectedLine(trace: $0.trace) })
    }

    /// A bootstrap chunk delivers the malformed batch's room: the chunk's unit, once committed, writes the same one
    /// line, carrying the trace of the chunk's request.
    @Test func malformedTimelineEventsOfABootstrapChunkAreCountedInOneErrorLine() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = SyntheticSync.baseState(room: Self.room, creator: Self.me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: Self.me)]
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [])])))
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        local.server.answerChunk(of: Self.room, with: Self.malformedRoom())
        let start = Date().addingTimeInterval(-1)

        // Act
        let report = try await BootstrapJob(parts: local.parts(), stop: SyncStopSwitch()).drain()
        let traces = local.server.chunkTraces
        let lines = try Self.malformedLines(since: start, of: traces)

        // Assert
        #expect(report.rooms == 1)
        #expect(lines == traces.map { Self.expectedLine(trace: $0) })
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

    /// The line the batch's unit writes when the response to the request traced `trace` commits.
    private static func expectedLine(trace: TraceID) -> String {
        "malformed timeline events: 2 kept inert, 1 dropped (missingKey=1 typeMismatch=2), trace \(trace)"
    }

    /// The stored streaming token, or none.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }

    /// The malformed-event lines since `start` that carry one of `traces`, in log order: lines other tests of this
    /// process write carry their own engines' traces and are left out.
    private static func malformedLines(since start: Date, of traces: [TraceID]) throws -> [String] {
        let suffixes = traces.map { ", trace \($0)" }
        return try syncErrors(since: start).filter { line in
            line.hasPrefix("malformed timeline events:") && suffixes.contains { line.hasSuffix($0) }
        }
    }

    /// This process's `error` entries on Fabric's sync category since `start`, read in-process from its own log store
    /// (no attach, no prompt).
    private static func syncErrors(since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@", BuildIdentity.bundleIdentifier, LogCategory.sync.rawValue)
        return try store.getEntries(at: store.position(date: start), matching: predicate).compactMap { entry in
            guard let log = entry as? OSLogEntryLog, log.level == .error else {
                return nil
            }
            return log.composedMessage
        }
    }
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
