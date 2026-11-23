import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The bootstrap's one request (DC 6.5, `BootstrapChunk`): every pending room's snapshot comes from one `/sync` without
/// `since`, which names the rooms only when they are few; the answer is applied most active first and only for the
/// planned rooms; a request the server did not answer in time is asked again unchanged after a backoff, and a server
/// that never answers in time is reported slow and left alone until the next run.
@Suite(.scratchDirectory)
struct BootstrapSingleRequestTests {
    /// Twenty-six planned rooms, more than a request names: one chunk request, whose filter names no rooms, fetches all of
    /// them; the answer also carries a room the skeleton never planned (a server answers every joined room), which is
    /// not applied; every planned room is done and at full state coverage, and the rooms were applied in the plan's
    /// order, the most recent activity first: with thirteen rooms to a unit, the snapshot's topics of the thirteen most
    /// active rooms were written at a commit before the other thirteen's.
    @Test func everyPendingRoomComesFromOneRequestNamingNoRoomsAndIsAppliedMostActiveFirst() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let rooms = (0..<26).map { "!room\($0):example.org" }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: rooms.enumerated().map { Self.skeletonRoom($1, ts: 1_000 + $0) })))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in Self.snapshotRoom(room) }
        local.server.answerUnnamedChunks(alsoWith: [Self.stranger])

        // Act
        let report = try await BootstrapJob(parts: local.parts(budget: try Self.halfPerUnit()), stop: SyncStopSwitch()).drain()
        let requests = local.server.chunkLog
        let order = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(TopicCommits.all, NoBindings()) }
        let states = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(PlanStateRows.all, NoBindings()) }
        let stranger = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(KnownRoom.byId, Self.stranger) }
        let coverages = try await local.read { snapshot throws(StoreFailure) in
            try rooms.map { room throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, room).first }
        }

        // Assert
        #expect(requests.count == 1)
        #expect(requests.first?.rooms.count == 26)
        #expect(requests.first.map(Self.filter(of:))?.contains("\"rooms\"") == false)
        #expect(report.chunks == 1)
        #expect(report.rooms == 26)
        let byRoom = Dictionary(uniqueKeysWithValues: order.map { ($0.room, $0.commit) })
        let mostActive = rooms.reversed().prefix(13).compactMap { byRoom[$0] }
        let leastActive = rooms.reversed().dropFirst(13).compactMap { byRoom[$0] }
        #expect(mostActive.count == 13 && leastActive.count == 13)
        #expect(Set(mostActive).count == 1 && Set(leastActive).count == 1)
        #expect((mostActive.max() ?? .max) < (leastActive.min() ?? .min))
        #expect(states.count == 26)
        #expect(states.allSatisfy { $0 == 3 })
        #expect(stranger.isEmpty)
        #expect(coverages.allSatisfy { $0?.hasSuffix("|2") == true })
    }

    /// Three planned rooms, few enough to name: the one chunk request's filter lists exactly them, and all three are done.
    @Test func aFewPendingRoomsAreNamedInTheOneRequest() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let rooms = (0..<3).map { "!few\($0):example.org" }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: rooms.enumerated().map { Self.skeletonRoom($1, ts: 1_000 + $0) })))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in Self.snapshotRoom(room) }

        // Act
        let report = try await BootstrapJob(parts: local.parts(), stop: SyncStopSwitch()).drain()
        let requests = local.server.chunkLog
        let states = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(PlanStateRows.all, NoBindings()) }

        // Assert
        #expect(requests.count == 1)
        #expect(requests.first.map(Self.filter(of:)).map { filter in rooms.allSatisfy { filter.contains("\"\($0)\"") } } == true)
        #expect(report.rooms == 3)
        #expect(states == [3, 3, 3])
    }

    /// A server that finishes the snapshot after the client stopped waiting: the first try's deadline passes
    /// (`lostAfterSend`) and the second meets a gateway's 504; each is followed by a backoff on the job's clock, and the
    /// third try, the identical request (the same query the server sees; only the client's attempt grew), is answered,
    /// as Synapse answers a repeat from its cache. The person chose another presence during the first backoff, which a
    /// newly read chunk would have sent as its `set_presence` and so a request the server computes anew; the repeat
    /// keeps the first's. Every room is done, and the job reported only that it fetches as usual.
    @Test func aSnapshotAnsweredAfterTheClientsDeadlineIsAskedAgainUnchangedAfterABackoff() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let rooms = (0..<26).map { "!late\($0):example.org" }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: rooms.enumerated().map { Self.skeletonRoom($1, ts: 1_000 + $0) })))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in Self.snapshotRoom(room) }
        local.server.failChunks(with: [.connectivity(.lostAfterSend), .serverUnavailable(status: 504)])
        let observer = StandingRecorder()
        let job = BootstrapJob(parts: local.parts(observer: observer), stop: SyncStopSwitch())

        let writer = local.writer

        // Act
        let drained = await Self.drain(job, on: local) {
            try? await SchemaFixture.write(writer) { txn throws(StoreFailure) in
                try txn.execute(ChoiceWrite.insert, Parameters(OwnPresence.unavailable), effect: .bookkeeping)
            }
        }
        let report = try drained.report.get()
        let requestsAtBackoff = drained.requestsAtSleeps
        let requests = local.server.chunkLog
        let states = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(PlanStateRows.all, NoBindings()) }

        // Assert
        #expect(requestsAtBackoff == [1, 2])
        #expect(requests.count == 3)
        #expect(Set(requests.map(\.query)).count == 1)
        #expect(Set(requests.map(\.rooms)).count == 1)
        #expect(requests.map(\.presence) == [.online, .online, .online])
        #expect(requests.map(\.attempt) == [0, 1, 1])
        #expect(report.failedChunks == 2)
        #expect(report.rooms == 26)
        #expect(report.slowServerPauses == 0)
        #expect(states.count == 26 && states.allSatisfy { $0 == 3 })
        #expect(observer.standings == [.fetching])
    }

    /// A retry request of the runtime (the path returned or changed, the Mac woke, the person acted) ends the pause
    /// after a failed chunk (L-4: up to an hour under `maintenance`): the chunk refused once waits 2 s, and the request
    /// asks it again at once, with the clock where it was, and every room is done.
    @Test func aRetryRequestEndsThePauseAfterAFailedChunk() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let rooms = (0..<3).map { "!back\($0):example.org" }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: rooms.enumerated().map { Self.skeletonRoom($1, ts: 1_000 + $0) })))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in Self.snapshotRoom(room) }
        local.server.failChunks(with: [.connectivity(.refused)])
        let stop = SyncStopSwitch()
        let job = BootstrapJob(parts: local.parts(), stop: stop)
        let task = local.time.activity.root("bootstrap") { () async -> Result<BootstrapReport, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await job.drain())
            } catch {
                return .failure(error)
            }
        }
        await local.time.settle()
        let inThePause = (requests: local.server.chunkLog.count, pause: local.time.nextDeadline?.after)
        let clockBefore = local.time.continuous.now.offset

        // Act
        stop.retrySoon()
        await local.time.settle()
        let afterTheRequest = local.server.chunkLog.count
        let clock = local.time.continuous.now.offset
        await local.time.advance(by: .seconds(2))
        let report = try await task.value.get()

        // Assert
        #expect(inThePause.requests == 1)
        #expect(inThePause.pause == .seconds(2))
        #expect(afterTheRequest == 2)
        #expect(clock == clockBefore)
        #expect(report.rooms == 3)
    }

    /// A server that does not answer the snapshot in time: after `BootstrapJob.slowServerLimit` identical tries, each
    /// unanswered and each but the last followed by a backoff, the job reports `serverSlow` once, waits its long pause
    /// (`slowServerPause`) and asks the same chunk again; answered then, every room is applied. A job that gave up for the
    /// run instead (the owner's report of 2026-11-22) sends no fifth request and leaves both rooms pending.
    @Test func aServerThatDoesNotAnswerInTimeIsReportedSlowAndAskedAgainAfterAPause() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let rooms = (0..<2).map { "!slow\($0):example.org" }
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: rooms.enumerated().map { Self.skeletonRoom($1, ts: 1_000 + $0) })))
        try await local.apply(through: "s1")
        local.server.answerOtherChunks { room in Self.snapshotRoom(room) }
        let limit = BootstrapJob.slowServerLimit
        local.server.failChunks(with: Array(repeating: NetworkFailure.connectivity(.lostAfterSend), count: limit))
        let observer = StandingRecorder()
        let job = BootstrapJob(parts: local.parts(observer: observer), stop: SyncStopSwitch())
        let before = local.time.continuous.now.offset

        // Act
        let drained = await Self.drain(job, on: local)
        let report = try drained.report.get()
        let requests = local.server.chunkLog
        let waited = local.time.continuous.now.offset - before
        let rows = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(PlanAttemptRows.all, NoBindings()) }

        // Assert
        #expect(drained.requestsAtSleeps == Array(1...limit))
        #expect(requests.count == limit + 1)
        #expect(Set(requests.map(\.query)).count == 1)
        #expect(report.slowServerPauses == 1)
        #expect(report.rooms == 2)
        #expect(waited >= BootstrapJob.slowServerPause)
        #expect(observer.standings.first == .serverSlow)
        #expect(rows.allSatisfy { $0.hasPrefix("3|") })
    }

    /// Drains `job` as a tracked task of `local`'s clocks, ending each of its waits at its deadline (the clock moves by
    /// exactly the backoff), and returns its outcome with the chunk requests made by each wait.
    private static func drain(
        _ job: BootstrapJob, on local: LocalEngine, atFirstSleep: @escaping @Sendable () async -> Void = {}
    ) async -> DrainedJob {
        let time = local.time
        let server = local.server
        let task = time.activity.root("bootstrap") { () async -> Result<BootstrapReport, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await job.drain())
            } catch {
                return .failure(error)
            }
        }
        let waker = Task {
            var requests: [Int] = []
            while !Task.isCancelled, case .reached = await time.continuous.sleepers(atLeast: 1) {
                await time.settle()
                guard let next = time.nextDeadline else {
                    continue
                }
                if requests.isEmpty {
                    await atFirstSleep()
                }
                requests.append(server.chunkLog.count)
                await time.advance(by: next.after)
            }
            return requests
        }
        let report = await task.value
        waker.cancel()
        return DrainedJob(report: report, requestsAtSleeps: await waker.value)
    }

    /// A room the snapshot answers that the skeleton never planned.
    private static let stranger = "!stranger:example.org"

    /// A budget of thirteen rooms per unit, so the commits of the two units show which half was applied first.
    private static func halfPerUnit() throws -> SegmentBudget {
        try SegmentBudget(toDeviceEvents: 100, rooms: 13, events: 1_000, bytes: 1_024 * 1_024, partEvents: 500, partBytes: 512 * 1_024, receiptGroup: 500)
    }

    /// The `filter` query parameter of `request`.
    private static func filter(of request: ScriptedChunkRequest) -> String {
        request.query.first { $0.hasPrefix("filter=") } ?? ""
    }

    /// The skeleton's member of `rooms.join` for `room`: its state and one message at `ts`, so a later `ts` is more
    /// recent activity.
    private static func skeletonRoom(_ room: String, ts: Int) -> String {
        let tag = room.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        return SyntheticSync.room(room, state: state(of: room), timeline: [SyntheticSync.message("$latest_\(tag)", sender: LocalEngine.me.rawValue, body: "hi", ts: ts)])
    }

    /// The snapshot's member for `room`: its state with a topic the skeleton did not carry.
    private static func snapshotRoom(_ room: String) -> String {
        let tag = room.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        let topic = SyntheticSync.state("$topic_\(tag)", type: "m.room.topic", key: "", sender: LocalEngine.me.rawValue, content: #"{"topic":"t"}"#)
        return SyntheticSync.room(room, state: state(of: room) + [topic], timeline: [])
    }

    /// The state of a room the account's user created and joined.
    private static func state(of room: String) -> [String] {
        SyntheticSync.baseState(room: room, creator: LocalEngine.me.rawValue, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: LocalEngine.me.rawValue)]
    }
}

/// How a drained job ended.
private struct DrainedJob: Sendable {
    /// Its outcome.
    let report: Result<BootstrapReport, SyncEngineFailure>
    /// The chunk requests made before each of its waits on the clock.
    let requestsAtSleeps: [Int]
}

/// Records the bootstrap standings the job reports.
private final class StandingRecorder: SyncObserver {
    /// The standings, in order.
    private let reported = Mutex<[SnapshotStanding]>([])

    /// The standings reported so far.
    var standings: [SnapshotStanding] {
        reported.withLock { $0 }
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}
    /// Ignored.
    func progressed(_ progress: SyncProgress) {}
    /// Ignored.
    func health(_ health: SyncHealth) {}
    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}

    /// Records `standing`.
    func bootstrap(_ standing: SnapshotStanding) {
        reported.withLock { $0.append(standing) }
    }
}

/// The commit at which each room's `m.room.topic` was written, earliest first.
private enum TopicCommits: StoreQuery {
    /// Every room with a topic.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The room and the commit.
    typealias Row = TopicCommit

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, s.written_commit FROM room_state AS s JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE s.type = 'm.room.topic' ORDER BY s.written_commit, r.room_id
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room's topic commit.
private struct TopicCommit: Sendable, SQLRowDecodable {
    /// The room ID.
    let room: String
    /// The commit.
    let commit: Int64

    /// Decodes `room_id, written_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        commit = try row.int64(1)
    }
}

/// Every plan row's state, by room ID.
private enum PlanStateRows: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT p.state FROM bootstrap_plan AS p JOIN room_ref AS r ON r.room_nid = p.room_nid ORDER BY r.room_id"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Every plan row's `state|attempts`, by room ID.
private enum PlanAttemptRows: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// `state|attempts`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT p.state || '|' || p.attempts FROM bootstrap_plan AS p JOIN room_ref AS r ON r.room_nid = p.room_nid ORDER BY r.room_id"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether the store holds a room's metadata.
private enum KnownRoom: StoreQuery {
    /// By room ID.
    case byId

    /// The room ID.
    typealias Bindings = String
    /// The room ID, when known.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The person's presence choice.
private enum ChoiceWrite: StoreStatement {
    /// The one row.
    case insert

    /// The choice.
    typealias Bindings = Parameters<OwnPresence>

    /// The SQL.
    var sql: StaticString { "INSERT INTO presence_outbox (id, desired, revision, sent_revision) VALUES (1, ?1, 1, NULL)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
