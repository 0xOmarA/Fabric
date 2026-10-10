import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// A batch whose continuity is `.initial(previous: token)` (EI 1.14): `e2ee.queryKeys` asks `GET /keys/changes`
/// for the gap between the old and the new stream, marks only the users it lists dirty, untracks those who left
/// (never the own user), and marks every tracked user dirty when the server refuses the old token.
@Suite(.scratchDirectory)
struct KeysChangesTests {
    /// The four users the account tracks before the batch, the own user first.
    private struct People {
        /// The own user.
        let alice: UserId
        /// Listed as changed in the scenarios that answer.
        let bob: UserId
        /// Never listed.
        let carol: UserId
        /// Listed as left in the scenarios that answer.
        let dave: UserId

        /// Every tracked user.
        var all: [UserId] { [alice, bob, carol, dave] }
    }

    /// A store whose users are tracked with fresh lists, and the gap a restarted stream leaves.
    private struct Restart {
        /// The store.
        let unit: CoreUnitStore
        /// Its tracked users.
        let people: People
        /// The last committed token of the older stream.
        let previous: SyncToken
        /// The new stream's first `next_batch`.
        let next: SyncToken
    }

    /// A unit store over `server` whose four users are tracked with fresh lists and no live query loop, so the
    /// only requests the engine makes come from the batch under test.
    private static func freshStore(server: KeysChangesServer) async throws -> Restart {
        let unit = try await CoreUnitStore.make(sender: server)
        let people = People(
            alice: unit.own.user, bob: try UserId("@bob:fabric.test"), carol: try UserId("@carol:fabric.test"),
            dave: try UserId("@dave:other.test"))
        let tracker = DeviceTracker(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in
            _ = try tracker.track(people.all, in: &txn)
            let batch = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            let empty = DeviceKeysQueryResult(failedServers: [], devices: [:], masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
            _ = try DeviceQueryApplication.apply(empty, to: batch, validation: .never, in: &txn)
            try txn.execute(UnitQueryLoopEnd.all, NoBindings(), effect: .bookkeeping)
        }
        return Restart(unit: unit, people: people, previous: try SyncToken("s1_old_stream"), next: try SyncToken("s9_new_stream"))
    }

    /// Ingests a restarted stream's key metadata (no `device_lists`, counts that ask for nothing) and runs the
    /// `/keys/changes` intent it created until it settles.
    private static func ingestRestartAndRun(_ restart: Restart) async throws -> IntentOutcome {
        let unit = restart.unit
        let counts = try OneTimeKeyCounts(json: try JSONDocument.parse(Array(#"{"signed_curve25519": 50}"#.utf8)).root)
        let metadata = KeyMetadata(
            deviceLists: .unknown(.notReportedByServer), oneTimeKeyCounts: .known(counts), unusedFallbackKeyTypes: .known(["signed_curve25519"]))
        let context = IngestContext(
            continuity: .initial(previous: restart.previous), nextBatch: restart.next, issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: 0)
        let ingest = unit.ingest
        try await unit.write { txn throws(StoreFailure) in try ingest.applyKeyMetadata(metadata, context: context, in: &txn) }
        let key = DeviceTracker.changesKey(since: restart.previous, until: restart.next)
        let holder = try await unit.read { txn throws(StoreFailure) in try txn.query(UnitLiveIntent.holder, key.bytes).first }
        let id = try IntentID(bytes: try #require(holder, "the batch created no /keys/changes intent"))
        return try await unit.runEngine(until: id)
    }

    /// Each user's tracking and list state after the run, in `users` order.
    private static func states(of users: [UserId], in unit: CoreUnitStore) async throws -> [TrackedUserLookup] {
        try await unit.read { txn throws(StoreFailure) in
            try users.map { user throws(StoreFailure) -> TrackedUserLookup in
                guard case .interned(let nid) = try txn.lookup(user) else { return .confirmedAbsent }
                return try TrackedUserStore.user(nid, in: txn)
            }
        }
    }

    /// Whether `lookup` is a tracked user whose list is `dirty`.
    private static func isTrackedAndDirty(_ lookup: TrackedUserLookup) -> Bool {
        guard case .found(let record) = lookup else { return false }
        return record.tracking == .tracked && record.listState == .dirty
    }

    /// Whether `lookup` is a tracked user whose list is `fresh`.
    private static func isTrackedAndFresh(_ lookup: TrackedUserLookup) -> Bool {
        guard case .found(let record) = lookup, case .fresh = record.listState else { return false }
        return record.tracking == .tracked
    }

    /// The server answers the gap with Bob changed (and a user nobody tracks) and Dave left: the request carries
    /// the old token as `from` and the new `next_batch` as `to`, only Bob is queried next, Alice and Carol stay
    /// fresh and Dave is no longer tracked.
    @Test(.timeLimit(.minutes(1)))
    func restartedStreamAsksKeysChangesAndDirtiesOnlyListedUsers() async throws {
        // Arrange
        let server = KeysChangesServer(
            changes: .answer(GetKeysChangesResponse(changed: ["@bob:fabric.test", "@stranger:fabric.test"], left: ["@dave:other.test"])))
        let restart = try await Self.freshStore(server: server)

        // Act
        let outcome = try await Self.ingestRestartAndRun(restart)

        // Assert
        #expect(outcome == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(server.requests == [.changes(from: restart.previous, to: restart.next), .query([restart.people.bob])])
        let states = try await Self.states(of: restart.people.all, in: restart.unit)
        #expect(Self.isTrackedAndFresh(states[0]))
        #expect(Self.isTrackedAndDirty(states[1]))
        #expect(Self.isTrackedAndFresh(states[2]))
        guard case .found(let dave) = states[3] else {
            Issue.record("Dave lost his row")
            return
        }
        #expect(dave.tracking == .untracked)
    }

    /// The server refuses the old token definitively: every tracked list becomes dirty and the next query asks
    /// for all four users.
    @Test(.timeLimit(.minutes(1)))
    func refusedKeysChangesDirtiesEveryTrackedUser() async throws {
        // Arrange
        let server = KeysChangesServer(changes: .failure(.rejected(.invalidParam, status: 400)))
        let restart = try await Self.freshStore(server: server)

        // Act
        let outcome = try await Self.ingestRestartAndRun(restart)

        // Assert
        #expect(outcome == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        let requests = server.requests
        #expect(requests.first == .changes(from: restart.previous, to: restart.next))
        guard requests.count == 2, case .query(let queried) = requests[1] else {
            Issue.record("expected one query after the refusal: \(requests)")
            return
        }
        #expect(Set(queried) == Set(restart.people.all))
        let states = try await Self.states(of: restart.people.all, in: restart.unit)
        #expect(states.allSatisfy(Self.isTrackedAndDirty))
    }

    /// `/keys/changes` listing the own user as left does not untrack it, as `device_lists.left` never does
    /// (EI 1.14): the user's other devices must stay known whatever rooms the account shares.
    @Test(.timeLimit(.minutes(1)))
    func keysChangesListingOwnUserAsLeftKeepsItTracked() async throws {
        // Arrange
        let server = KeysChangesServer(changes: .answer(GetKeysChangesResponse(changed: [], left: ["@alice:fabric.test", "@carol:fabric.test"])))
        let restart = try await Self.freshStore(server: server)

        // Act
        let outcome = try await Self.ingestRestartAndRun(restart)

        // Assert
        #expect(outcome == .succeeded)
        #expect(server.requests == [.changes(from: restart.previous, to: restart.next)])
        let states = try await Self.states(of: [restart.people.alice, restart.people.carol], in: restart.unit)
        #expect(Self.isTrackedAndFresh(states[0]))
        guard case .found(let carol) = states[1] else {
            Issue.record("Carol lost her row")
            return
        }
        #expect(carol.tracking == .untracked)
    }
}

/// A homeserver that answers `GET /keys/changes` as scripted, rejects `POST /keys/query` and every other
/// request with `M_FORBIDDEN` (which ends the query loop, leaving the lists as `/keys/changes` left them), and
/// logs the key requests it received.
final class KeysChangesServer: RequestSender {
    /// What `/keys/changes` does.
    enum ChangesReply: Sendable {
        /// Answers 200 with this body.
        case answer(GetKeysChangesResponse)
        /// Fails with this error.
        case failure(NetworkFailure)
    }

    /// A logged request.
    enum Request: Sendable, Equatable {
        /// `GET /keys/changes` with its tokens.
        case changes(from: SyncToken, to: SyncToken)
        /// `POST /keys/query` for these users.
        case query([UserId])
    }

    /// The scripted `/keys/changes` reply.
    private let changes: ChangesReply
    /// The key requests, in order.
    private let log = Mutex<[Request]>([])

    /// A server whose `/keys/changes` does `changes`.
    init(changes: ChangesReply) {
        self.changes = changes
    }

    /// The key requests received so far.
    var requests: [Request] {
        log.withLock { $0 }
    }

    /// Answers from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try answer(endpoint, trace: options.trace)
    }

    /// Answers from the script.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try answer(endpoint, trace: TraceID.random())
    }

    /// Logs `endpoint` and answers it.
    private func answer<E: Endpoint>(_ endpoint: E, trace: TraceID) throws(NetworkFailure) -> Received<E.Response> {
        if let query = endpoint as? DeviceKeysQuery {
            log.withLock { $0.append(.query(query.users)) }
        }
        guard let request = endpoint as? GetKeysChanges else {
            throw .rejected(.forbidden, status: 403)
        }
        log.withLock { $0.append(.changes(from: request.from, to: request.to)) }
        switch changes {
        case .answer(let body):
            guard let value = body as? E.Response else { throw .cancelled }
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: trace, attempt: 1))
        case .failure(let failure):
            throw failure
        }
    }
}

/// Ends the query loop the setup's tracking created, as its successful recording transaction would.
private enum UnitQueryLoopEnd: StoreStatement {
    /// Every `e2ee.queryKeys` intent.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent WHERE kind = 'e2ee.queryKeys'" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The live intent holding an idempotency key (`intent_live_key`).
private enum UnitLiveIntent: StoreQuery {
    /// By key.
    case holder

    /// The key bytes.
    typealias Bindings = [UInt8]
    /// The holder's intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE idempotency_key = ? AND state NOT IN (5, 6)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
