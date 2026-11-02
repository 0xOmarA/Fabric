import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// A `state_after` that lags its own timeline for the history visibility (DC 6.10): the timeline carries a newer
/// `m.room.history_visibility` than the block, which tuwunel takes from the room's state before the event, the same race
/// that leaves a member's join out. The block stays the room's state; the room's recipients and its visibility read
/// unknown until a complete snapshot fetched after that delta lands (`sync.refreshRoomState`), so whether invited members
/// get the key and the `shared_history` flag of a new session never follow the old visibility, and a snapshot fetched
/// before the delta neither ends the wait nor completes anything.
@Suite(.scratchDirectory)
struct LaggingStateAfterRefreshTests {
    /// Carol, invited to the room.
    static let carol = try! UserId("@carol:example.org")

    /// The two changes: from `shared`, which gives invited members the key, to `joined`, which does not, and back.
    static let changes = [
        VisibilityChange(stored: "shared", timeline: "joined", invitedAfter: []),
        VisibilityChange(stored: "joined", timeline: "shared", invitedAfter: [carol]),
    ]

    /// The room's visibility is `change.stored` with Carol invited, and a state refresh fetched its snapshot just before
    /// the delta whose timeline changes the visibility to `change.timeline` while its block lacks the change. The
    /// recipients and the visibility read unknown from that delta on; the refresh's snapshot, fetched earlier, is not
    /// applied and the refresh starts over; while the new snapshot's chunks land the room still waits; once it finished,
    /// the recipients follow the new visibility, and Carol gets the key exactly when it is `shared`.
    @Test(arguments: changes)
    func aLaggingHistoryVisibilityHoldsTheRecipientsUntilARefreshFetchedAfterItLands(_ change: VisibilityChange) async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let server = StateServer()
        let limits = try SnapshotChunkLimits(events: 3, bytes: 1_048_576, batch: 25)
        let kind = RefreshRoomStateKind(
            steps: StateSnapshotSteps(
                sender: server, account: harness.fixture.store.account, readers: harness.readers, paths: harness.fixture.store.paths,
                ingest: harness.ingest, limits: limits))
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(Self.state(visibility: change.stored).map { try $0.decoded })))
        let before = try await Self.recipients(harness)
        server.answer(Self.state(visibility: change.stored))
        let capturing = RefreshRoomStatePayload(intent: IntentID.random(), room: RoomEvents.room, progress: .capturing)
        let fetching = try await Self.next(kind.runStep(.capture, capturing, harness), expecting: .fetchState)
        let earlySnapshot = try await Self.next(kind.runStep(.fetchState, fetching, harness), expecting: .applyState)
        let changed = Self.visibility(change.timeline, id: "$visibilityChanged")
        let lagging = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [try changed.decoded]))
        let held = try await Self.recipients(harness)
        let heldVisibility = try await harness.read { snapshot throws(StoreFailure) in try harness.facts.historyVisibility(of: RoomEvents.room, in: snapshot) }
        server.answer(Self.state(visibility: change.timeline, id: "$visibilityChanged"))

        // Act
        let restarted = try await Self.next(kind.runStep(.applyState, earlySnapshot, harness), expecting: .capture)
        let afterTheEarlySnapshot = try await Self.recipients(harness)
        let refetching = try await Self.next(kind.runStep(.capture, restarted, harness), expecting: .fetchState)
        var applying = try await Self.next(kind.runStep(.fetchState, refetching, harness), expecting: .applyState)
        applying = try await Self.next(kind.runStep(.applyState, applying, harness), expecting: .applyState)
        let midway = try await Self.recipients(harness)
        var result = try await kind.runStep(.applyState, applying, harness)
        while case .next(.applyState, let next) = result {
            result = try await kind.runStep(.applyState, next, harness)
        }
        let after = try await Self.recipients(harness)
        let afterVisibility = try await harness.read { snapshot throws(StoreFailure) in try harness.facts.historyVisibility(of: RoomEvents.room, in: snapshot) }

        // Assert
        let invitedBefore = change.stored == "shared" ? [Self.carol] : []
        #expect(before == .known(invited: invitedBefore))
        #expect(lagging.refresh == .needed)
        #expect(held == .unknown)
        #expect(heldVisibility == .unknown(.partialData))
        #expect(afterTheEarlySnapshot == .unknown)
        #expect(midway == .unknown)
        guard case .next(.discardSpill, _) = result else {
            Issue.record("the refresh did not finish: \(result)")
            return
        }
        #expect(after == .known(invited: change.invitedAfter))
        #expect(afterVisibility == .known(HistoryVisibility(wireValue: change.timeline)))
    }

    /// A refresh whose snapshot finished is at `discardSpill` when the delta whose timeline changes the visibility to
    /// `joined` while its block lacks the change commits: the delta's queueing finds the refresh's key held and adds no
    /// refresh, so the refresh itself goes back to `capture` instead of ending, and the room waits until its new snapshot,
    /// which shows the change, lands; that refresh then ends.
    @Test func aLaggingDeltaAfterTheRefreshsLastChunkSendsTheRefreshBackToCapture() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let server = StateServer()
        let kind = RefreshRoomStateKind(
            steps: StateSnapshotSteps(
                sender: server, account: harness.fixture.store.account, readers: harness.readers, paths: harness.fixture.store.paths,
                ingest: harness.ingest))
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(Self.state(visibility: "shared").map { try $0.decoded })))
        server.answer(Self.state(visibility: "shared"))
        let capturing = RefreshRoomStatePayload(intent: IntentID.random(), room: RoomEvents.room, progress: .capturing)
        let fetching = try await Self.next(kind.runStep(.capture, capturing, harness), expecting: .fetchState)
        let applying = try await Self.next(kind.runStep(.fetchState, fetching, harness), expecting: .applyState)
        let finished = try await Self.next(kind.runStep(.applyState, applying, harness), expecting: .discardSpill)
        let refreshed = try await Self.recipients(harness)
        let changed = Self.visibility("joined", id: "$visibilityChanged")
        let lagging = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [try changed.decoded]))
        server.answer(Self.state(visibility: "joined", id: "$visibilityChanged"))

        // Act
        let restarted = try await Self.next(kind.runStep(.discardSpill, finished, harness), expecting: .capture)
        let held = try await Self.recipients(harness)
        let refetching = try await Self.next(kind.runStep(.capture, restarted, harness), expecting: .fetchState)
        let reapplying = try await Self.next(kind.runStep(.fetchState, refetching, harness), expecting: .applyState)
        let refinished = try await Self.next(kind.runStep(.applyState, reapplying, harness), expecting: .discardSpill)
        let ended = try await kind.runStep(.discardSpill, refinished, harness)
        let after = try await Self.recipients(harness)

        // Assert
        #expect(refreshed == .known(invited: [Self.carol]))
        #expect(lagging.refresh == .needed)
        #expect(restarted.progress == .capturing)
        #expect(held == .unknown)
        guard case .succeeded = ended else {
            Issue.record("the second refresh did not end: \(ended)")
            return
        }
        #expect(after == .known(invited: []))
    }

    /// A room confirmed unencrypted, whose refresh fetched its snapshot just before the delta that carries Dave's join
    /// only in its timeline: the delta marks only the member list partial (no state refresh is asked for there), and the
    /// refresh's snapshot, which lacks Dave, sets the state `full` but leaves the list partial, so the first send after
    /// the room turns encrypted reads the members rather than sharing the key without Dave.
    @Test func aRefreshFetchedBeforeALaggingJoinLeavesAnUnencryptedRoomsMemberListPartial() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let server = StateServer()
        let kind = RefreshRoomStateKind(
            steps: StateSnapshotSteps(
                sender: server, account: harness.fixture.store.account, readers: harness.readers, paths: harness.fixture.store.paths,
                ingest: harness.ingest))
        let plain = Self.state(visibility: "shared", encrypted: false)
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(plain.map { try $0.decoded })))
        server.answer(plain)
        let capturing = RefreshRoomStatePayload(intent: IntentID.random(), room: RoomEvents.room, progress: .capturing)
        let fetching = try await Self.next(kind.runStep(.capture, capturing, harness), expecting: .fetchState)
        let earlySnapshot = try await Self.next(kind.runStep(.fetchState, fetching, harness), expecting: .applyState)
        let dave = try RoomEvents.state("m.room.member", "@dave:example.org", #"{"membership":"join"}"#, id: "$dave", sender: "@dave:example.org")
        let lagging = try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [dave]))

        // Act
        let finished = try await Self.next(kind.runStep(.applyState, earlySnapshot, harness), expecting: .discardSpill)
        let commit = try await harness.commit()
        let presence = try await harness.meta(RoomEvents.room)

        // Assert
        #expect(lagging.refresh == .notNeeded)
        #expect(finished.progress == .finished)
        guard case .known(let meta) = presence else {
            Issue.record("the room has no metadata: \(presence)")
            return
        }
        #expect(meta.stateCoverage == .full(asOf: commit))
        #expect(meta.memberCoverage == .partial(.partialData))
    }

    /// A complete snapshot fetched outside the stream before the lagging delta (a bootstrap chunk) leaves the room
    /// waiting; one fetched after it ends the wait.
    @Test func aCompleteSnapshotFetchedBeforeALaggingDeltaLeavesTheRoomWaiting() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let shared = Self.state(visibility: "shared")
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(shared.map { try $0.decoded })))
        let early = try await harness.commit()
        let changed = Self.visibility("joined", id: "$visibilityChanged")
        try await harness.apply(try RoomEvents.join(RoomEvents.after([]), timeline: [try changed.decoded]))
        let late = try await harness.commit()
        let joined = Self.state(visibility: "joined", id: "$visibilityChanged")

        // Act
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(shared.map { try $0.decoded })), from: .fetchedSnapshot(issuedAt: early))
        let held = try await Self.recipients(harness)
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(joined.map { try $0.decoded })), from: .fetchedSnapshot(issuedAt: late))
        let after = try await Self.recipients(harness)

        // Assert
        #expect(held == .unknown)
        #expect(after == .known(invited: []))
    }

    /// The room's state: `RoomEvents.baseRoom` of a room encrypted unless `encrypted` is false, with its history
    /// visibility `visibility` (event `id`), and Carol invited by Alice.
    static func state(visibility: String, id: String = "$visibility", encrypted: Bool = true) -> [StateEventText] {
        let alice = "@alice:example.org"
        let encryption = StateEventText(
            id: "$encryption", type: "m.room.encryption", key: "", sender: alice, content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        return [
            StateEventText(id: "$create", type: "m.room.create", key: "", sender: alice, content: #"{"room_version":"11"}"#),
            StateEventText(id: "$alice", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join","displayname":"Alice"}"#),
            StateEventText(id: "$power", type: "m.room.power_levels", key: "", sender: alice, content: #"{"users":{"@alice:example.org":100}}"#),
            StateEventText(id: "$rules", type: "m.room.join_rules", key: "", sender: alice, content: #"{"join_rule":"invite"}"#),
            Self.visibility(visibility, id: id),
            StateEventText(id: "$name", type: "m.room.name", key: "", sender: alice, content: #"{"name":"Base"}"#),
            StateEventText(id: "$me", type: "m.room.member", key: "@me:example.org", sender: "@me:example.org", content: #"{"membership":"join","displayname":"Me"}"#),
            StateEventText(id: "$carolInvited", type: "m.room.member", key: carol.rawValue, sender: alice, content: #"{"membership":"invite"}"#),
        ] + (encrypted ? [encryption] : [])
    }

    /// An `m.room.history_visibility` of `visibility`, sent by Alice.
    static func visibility(_ visibility: String, id: String) -> StateEventText {
        StateEventText(id: id, type: "m.room.history_visibility", key: "", sender: "@alice:example.org", content: #"{"history_visibility":"\#(visibility)"}"#)
    }

    /// The room's recipients as the encryption reads them.
    static func recipients(_ harness: RoomStateHarness) async throws -> RecipientReading {
        RecipientReading(try await harness.read { snapshot throws(StoreFailure) in try harness.facts.recipients(of: RoomEvents.room, in: snapshot) })
    }

    /// The payload of `result`, which must continue at `step`.
    static func next(_ result: StepResult<RefreshStep, RefreshRoomStatePayload>, expecting step: RefreshStep) throws -> RefreshRoomStatePayload {
        guard case .next(let actual, let payload) = result, actual == step else {
            throw RefreshStepError.unexpected("\(result), expected \(step)")
        }
        return payload
    }
}

/// One history visibility change: the stored value, the value the lagging delta's timeline carries, and the invited
/// members who get the key once the refreshed state shows it.
struct VisibilityChange: Sendable, CustomTestStringConvertible {
    /// The visibility before.
    let stored: String
    /// The visibility only the timeline carries.
    let timeline: String
    /// The invited recipients after the refresh.
    let invitedAfter: [UserId]

    /// `stored -> timeline`.
    var testDescription: String { "\(stored) -> \(timeline)" }
}

/// The recipients of the room in the terms the tests compare: unknown, or known with the invited members.
enum RecipientReading: Sendable, Equatable {
    /// The encryption must wait.
    case unknown
    /// Alice and the account, joined, and these invited members.
    case known(invited: [UserId])
    /// Anything else.
    case other(String)

    /// The reading of `knowledge`.
    init(_ knowledge: Knowledge<RecipientSet>) {
        switch knowledge {
        case .unknown(.partialData):
            self = .unknown
        case .known(let set) where set.joined.map(\.rawValue).sorted() == ["@alice:example.org", "@me:example.org"]:
            self = .known(invited: set.invited)
        default:
            self = .other("\(knowledge)")
        }
    }
}

/// A state event as JSON text, readable by the stream (without `room_id`) and by `GET /state` (with it).
struct StateEventText: Sendable {
    /// The event ID.
    let id: String
    /// The type.
    let type: String
    /// The state key.
    let key: String
    /// The sender.
    let sender: String
    /// The content's JSON text.
    let content: String

    /// The event as the stream delivers it into `RoomEvents.room`.
    var decoded: Decoded<TimelineEvent> {
        get throws { try RoomEvents.state(type, key, content, id: id, sender: sender) }
    }

    /// The event as `GET /rooms/{roomId}/state` lists it.
    var listed: String {
        #"{"event_id":"\#(id)","room_id":"\#(RoomEvents.room.rawValue)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1700000000000,"content":\#(content)}"#
    }
}

/// A refresh step went somewhere the test did not expect.
enum RefreshStepError: Error {
    /// What happened instead.
    case unexpected(String)
}

extension RefreshRoomStateKind {
    /// Runs `step` the way the intent engine does: a local step in one transaction, a remote step outside any transaction
    /// followed by its record in one.
    func runStep(_ step: RefreshStep, _ payload: RefreshRoomStatePayload, _ harness: RoomStateHarness) async throws
        -> StepResult<RefreshStep, RefreshRoomStatePayload>
    {
        switch placement(of: step) {
        case .local:
            return try await harness.write { txn throws(StoreFailure) in try runLocal(step, payload, in: &txn) }
        case .remote:
            let response = try await runRemote(step, payload, trace: TraceID.random())
            return try await harness.write { txn throws(StoreFailure) in try record(step, response, payload, in: &txn) }
        }
    }
}

/// A server answering `GET /rooms/{roomId}/state` with the events it was last given; any other request fails as a local
/// fault.
final class StateServer: RequestSender {
    /// The answer's body.
    private let body = Mutex<[UInt8]>(Array("[]".utf8))
    /// The instant answers carry.
    private let clock = ManualClock()

    /// Answers every later `GET /state` with `events`.
    func answer(_ events: [StateEventText]) {
        let text = "[\(events.map(\.listed).joined(separator: ","))]"
        body.withLock { $0 = Array(text.utf8) }
    }

    /// Answers `GET /state`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint is GetRoomState else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        let bytes = body.withLock { $0 }
        do {
            let response = try E.decode(HTTPResponse(status: 200, body: .memory(bytes)))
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
