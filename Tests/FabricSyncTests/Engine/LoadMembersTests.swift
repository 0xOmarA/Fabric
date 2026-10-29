import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// `sync.loadMembers` (DC 9.3 "fetch on open"; spec "Lazy-loading room members": a client that needs every member
/// calls `/members` with `at` set to its sync token): a lazily loaded room's whole member list is read with one
/// `GET /members?at=<stored token>` whatever the room's size, written in bounded parts, and marked complete only by
/// the last part. Before it existed, a room over 500 members, or one whose senders were all known, stayed partial
/// for good (R169).
///
/// The room is synced once from a scripted skeleton response, which lazy-loads members: the store holds the user's and
/// Bob's member events of a room whose summary counts 2,000 joined members. Steps run either through the intent
/// engine, waited for through the intent's handle, or one by one in the test's own transactions.
@Suite(.scratchDirectory)
struct LoadMembersTests {
    /// The room.
    static let room = "!crowd:example.org"
    /// Bob, the one other member the skeleton carried.
    static let bob = "@bob:example.org"
    /// The token the skeleton stored.
    static let token = "s1"

    /// A partial room with a joined-count hint of 2,000 (over `sync.resolveSenders`' 500): one loading sends exactly one
    /// `GET /members` whose `at` is the stored token, leaves the member list complete with every member the server
    /// listed (24 here: the hint only makes the room large), and a second request while the first is live reuses it
    /// instead of queueing another.
    @Test func loadAllMembersFetchesWithAtAndCompletesCoverage() async throws {
        // Arrange
        let synced = try await Self.synced(members: 24, joined: 2_000)
        let roomId = try RoomId(Self.room)
        let creator = IntentCreator(kinds: synced.kinds)
        let partialBefore = try await synced.coverage()

        // Act
        let ids = try await SchemaFixture.write(synced.local.writer) { txn throws(StoreFailure) in
            [
                try LoadMembersKind.enqueue(roomId, source: .internalWork, trace: TraceID.random(), creator: creator, in: &txn),
                try LoadMembersKind.enqueue(roomId, source: .internalWork, trace: TraceID.random(), creator: creator, in: &txn),
            ]
        }
        let queued = try await synced.liveLoadings()
        let outcome = try await synced.runEngine(until: ids[0])
        let coverage = try await synced.coverage()
        let members = try await synced.memberCount()

        // Assert
        #expect(partialBefore == MemberCoverage.partial.rawValue)
        #expect(ids[0] == ids[1])
        #expect(queued == 1)
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(synced.server.ats == [Self.token])
        #expect(coverage == MemberCoverage.complete.rawValue)
        #expect(members == 24)
        #expect(!synced.spillExists(of: ids[0]))
    }

    /// With parts of at most 3 events, 8 members are written in three transactions of 3, 3 and 2 events: the list stays
    /// partial after each of the first two and is complete only after the third, and the spill file is deleted last.
    @Test func membersAreWrittenInBoundedPartsAndCompleteOnlyWithTheLast() async throws {
        // Arrange
        let synced = try await Self.synced(members: 8)
        let kind = synced.kind(limits: try SnapshotChunkLimits(events: 3, bytes: 1_048_576, batch: 25))
        var payload = try await synced.planned(by: kind)
        _ = try await kind.runRemote(.fetchMembers, payload, trace: TraceID.random())
        payload = try await synced.recorded(.spilled, payload, by: kind)

        // Act
        var steps: [LoadMembersStep] = []
        var readings: [PartReading] = []
        while case .applying = payload.progress {
            let result = try await synced.runLocal(.applyMembers, payload, by: kind)
            guard case .next(let step, let next) = result else {
                break
            }
            steps.append(step)
            readings.append(PartReading(members: try await synced.memberCount(), coverage: try await synced.coverage()))
            payload = next
        }
        let discarded = try await synced.runLocal(.discardSpill, payload, by: kind)

        // Assert
        #expect(steps == [.applyMembers, .applyMembers, .discardSpill])
        let partial = MemberCoverage.partial.rawValue
        let complete = MemberCoverage.complete.rawValue
        #expect(readings == [PartReading(members: 3, coverage: partial), PartReading(members: 6, coverage: partial), PartReading(members: 8, coverage: complete)])
        #expect(Self.succeeded(discarded))
        #expect(!synced.spillExists(of: payload.intent))
    }

    /// The spill file is gone between two parts (an ownership change empties `staging/spill/`): the next part writes
    /// nothing and plans the read again, and the list stays partial.
    @Test func aMissingSpillFileBetweenPartsPlansTheReadAgain() async throws {
        // Arrange
        let synced = try await Self.synced(members: 8)
        let kind = synced.kind(limits: try SnapshotChunkLimits(events: 3, bytes: 1_048_576, batch: 25))
        var payload = try await synced.planned(by: kind)
        _ = try await kind.runRemote(.fetchMembers, payload, trace: TraceID.random())
        payload = try await synced.recorded(.spilled, payload, by: kind)
        guard case .next(_, let afterFirst) = try await synced.runLocal(.applyMembers, payload, by: kind) else {
            Issue.record("the first part did not continue")
            return
        }
        synced.deleteSpill(of: payload.intent)

        // Act
        let result = try await synced.runLocal(.applyMembers, afterFirst, by: kind)
        let members = try await synced.memberCount()
        let coverage = try await synced.coverage()

        // Assert
        guard case .next(let step, let next) = result else {
            Issue.record("the part did not plan again: \(result)")
            return
        }
        #expect(step == .plan)
        #expect(next.progress == .planning)
        #expect(members == 3)
        #expect(coverage == MemberCoverage.partial.rawValue)
    }

    /// Once the list is complete, a new loading's plan ends at once and sends no request.
    @Test func aCompleteListIsNotLoadedAgain() async throws {
        // Arrange
        let synced = try await Self.synced(members: 4)
        let roomId = try RoomId(Self.room)
        let creator = IntentCreator(kinds: synced.kinds)
        let first = try await SchemaFixture.write(synced.local.writer) { txn throws(StoreFailure) in
            try LoadMembersKind.enqueue(roomId, source: .internalWork, trace: TraceID.random(), creator: creator, in: &txn)
        }
        _ = try await synced.runEngine(until: first)
        let kind = synced.kind(limits: .standard)

        // Act
        let result = try await synced.runLocal(.plan, LoadMembersPayload(intent: IntentID.random(), room: roomId, progress: .planning), by: kind)

        // Assert
        #expect(Self.succeeded(result))
        #expect(synced.server.ats.count == 1)
    }

    /// The `/members` answer holds Carol's leave, whose `unsigned.prev_content` is the join that accepted the
    /// third-party invitation `tok-members`: loading the list records the token (DC 9.9).
    @Test func aMembersAnswerRecordsTheTokensOfItsMemberEvents() async throws {
        // Arrange
        let carol = #"{"event_id":"$carol-left","room_id":"\#(Self.room)","type":"m.room.member","state_key":"@carol:example.org","sender":"@carol:example.org","origin_server_ts":1000,"content":{"membership":"leave"},"unsigned":{"prev_content":{"membership":"join","third_party_invite":{"display_name":"c…","signed":{"mxid":"@carol:example.org","token":"tok-members","signatures":{}}}}}}"#
        let synced = try await Self.synced(members: 3, extra: [carol])
        let roomId = try RoomId(Self.room)
        let creator = IntentCreator(kinds: synced.kinds)
        let id = try await SchemaFixture.write(synced.local.writer) { txn throws(StoreFailure) in
            try LoadMembersKind.enqueue(roomId, source: .internalWork, trace: TraceID.random(), creator: creator, in: &txn)
        }

        // Act
        _ = try await synced.runEngine(until: id)
        let tokens = try await synced.local.read { snapshot throws(StoreFailure) in try RoomThirdPartyInvites.read(of: roomId, in: snapshot).acceptedTokens }

        // Assert
        #expect(tokens == ["tok-members"])
    }

    /// Whether a step result ends the intent.
    static func succeeded(_ result: StepResult<LoadMembersStep, LoadMembersPayload>) -> Bool {
        if case .succeeded = result {
            return true
        }
        return false
    }

    /// A store that applied the skeleton of the room (the user's and Bob's members, a summary of `joined` joined members,
    /// `members` unless given) and a server answering `GET /members` with `members` member events: the user, Bob and
    /// synthetic members. The hint decides nothing about the answer, so a test of a large room's hint keeps the answer
    /// small.
    static func synced(members: Int, joined: Int? = nil, extra: [String] = []) async throws -> SyncedRoom {
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state = SyntheticSync.baseState(room: room, creator: bob, encrypted: false) + [
            SyntheticSync.ownJoin(of: room, user: me), SyntheticSync.state("$bob", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#),
        ]
        let summary = #""summary":{"m.joined_member_count":\#(joined ?? members),"m.invited_member_count":0},"#
        let joined = #""\#(room)":{\#(summary)"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(SyntheticSync.message("$hello", sender: bob, body: "hello"))],"limited":false,"prev_batch":"p"}}"#
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: token, joined: [joined])))
        local.server.answer(since: token, with: .body(SyntheticSync.response(nextBatch: token)))
        try await local.sync { snapshot throws(StoreFailure) in
            guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let stored) = record.phase else {
                return false
            }
            return stored.rawValue == token
        }
        let server = MembersServer(room: room, users: [me, bob] + (2..<max(members, 2)).map { "@m\($0):example.org" }, extra: extra)
        var kinds = local.kinds
        try kinds.register(LoadMembersKind(sender: server, account: local.fixture.store.account, paths: local.fixture.store.paths))
        return SyncedRoom(local: local, server: server, kinds: kinds)
    }
}

/// The member count and coverage code read after one part.
struct PartReading: Sendable, Equatable {
    /// `room_member` rows of the room.
    let members: Int64
    /// `room_meta.member_coverage`.
    let coverage: Int64?
}

/// The synced store, the members server and the kinds with `sync.loadMembers`.
struct SyncedRoom: Sendable {
    /// The store and its sync engine's parts.
    let local: LocalEngine
    /// The server answering `GET /members`.
    let server: MembersServer
    /// The engine's kinds with `sync.loadMembers` over `server`.
    let kinds: IntentKindRegistry

    /// A kind over the server with the part bounds `limits`.
    func kind(limits: SnapshotChunkLimits) -> LoadMembersKind {
        LoadMembersKind(sender: server, account: local.fixture.store.account, paths: local.fixture.store.paths, limits: limits)
    }

    /// Runs `step` of `kind` in one test transaction.
    func runLocal(_ step: LoadMembersStep, _ payload: LoadMembersPayload, by kind: LoadMembersKind) async throws
        -> StepResult<LoadMembersStep, LoadMembersPayload>
    {
        try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in try kind.runLocal(step, payload, in: &txn) }
    }

    /// The payload after a fresh loading's `plan`, which must go on to the read.
    func planned(by kind: LoadMembersKind) async throws -> LoadMembersPayload {
        let room = try RoomId(LoadMembersTests.room)
        let result = try await runLocal(.plan, LoadMembersPayload(intent: IntentID.random(), room: room, progress: .planning), by: kind)
        guard case .next(.fetchMembers, let payload) = result else {
            throw SyncedRoomError.unexpected("plan: \(result)")
        }
        return payload
    }

    /// The payload after recording `response` of the read, which must go on to the first part.
    func recorded(_ response: MemberLoadResponse, _ payload: LoadMembersPayload, by kind: LoadMembersKind) async throws -> LoadMembersPayload {
        let result = try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try kind.record(.fetchMembers, response, payload, in: &txn)
        }
        guard case .next(.applyMembers, let next) = result else {
            throw SyncedRoomError.unexpected("record: \(result)")
        }
        return next
    }

    /// Runs the intent engine over the store until intent `id` settles, then stops it.
    func runEngine(until id: IntentID) async throws -> IntentOutcome {
        let engine = IntentEngine(
            writer: local.writer, readers: local.readers, feed: local.feed, kinds: kinds, conditions: AlwaysOnline(), time: ManualTimeSource().timeSource, jitter: .none)
        let task = Task { try await engine.run() }
        let outcome = await engine.handle(for: id).outcome()
        task.cancel()
        _ = await task.result
        return outcome
    }

    /// The room's `member_coverage` code.
    func coverage() async throws -> Int64? {
        try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LoadMembersProbe.coverage, LoadMembersTests.room).first }
    }

    /// The room's `room_member` rows.
    func memberCount() async throws -> Int64 {
        try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LoadMembersProbe.members, LoadMembersTests.room).first ?? 0 }
    }

    /// The live `sync.loadMembers` intents.
    func liveLoadings() async throws -> Int64 {
        try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LiveLoadingsProbe.count, NoBindings()).first ?? 0 }
    }

    /// Whether intent `id`'s spill file exists.
    func spillExists(of id: IntentID) -> Bool {
        FileManager.default.fileExists(atPath: local.fixture.store.paths.spillFile(.intent(idBytes: id.bytes)).path(percentEncoded: false))
    }

    /// Deletes intent `id`'s spill file, as an ownership acquisition empties the spill folder.
    func deleteSpill(of id: IntentID) {
        try? FileManager.default.removeItem(at: local.fixture.store.paths.spillFile(.intent(idBytes: id.bytes)))
    }
}

/// A step went somewhere the test did not expect.
enum SyncedRoomError: Error {
    /// What happened instead.
    case unexpected(String)
}

/// A server answering `GET /rooms/{roomId}/members` with one join event per user, recording each request's `at`; any
/// other request fails as a local fault.
final class MembersServer: RequestSender {
    /// The `/members` body.
    private let body: [UInt8]
    /// The `at` of each request received, `""` for none.
    private let received = Mutex<[String]>([])
    /// The instant answers carry.
    private let clock = ManualClock()

    /// A server for `room`'s members `users`, followed by the member events `extra` (JSON texts).
    init(room: String, users: [String], extra: [String] = []) {
        let events = users.enumerated().map { index, user in
            #"{"event_id":"$member\#(index)","room_id":"\#(room)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1000,"content":{"membership":"join","displayname":"Member \#(index)"}}"#
        }
        body = Array(#"{"chunk":[\#((events + extra).joined(separator: ","))]}"#.utf8)
    }

    /// The `at` of each `/members` request so far.
    var ats: [String] {
        received.withLock { $0 }
    }

    /// Answers `/members`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard let members = endpoint as? GetMembersByRoom else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        received.withLock { $0.append(members.at ?? "") }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(body)))
            return Received(
                value: response, receivedAt: clock.continuousInstant, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// A room's member coverage and member rows, by room ID.
private enum LoadMembersProbe: StoreQuery {
    /// `room_meta.member_coverage`.
    case coverage
    /// The count of `room_member` rows.
    case members

    /// The room ID.
    typealias Bindings = String
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .coverage: "SELECT m.member_coverage FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
        case .members: "SELECT COUNT(*) FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the live `sync.loadMembers` intents.
private enum LiveLoadingsProbe: StoreQuery {
    /// Every live one.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.loadMembers' AND state IN (1, 2, 3)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
