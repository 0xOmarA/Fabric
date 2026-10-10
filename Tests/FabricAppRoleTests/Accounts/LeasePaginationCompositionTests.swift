import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The app role's history pagination as the composed window's account surface holds it (`AccountSurface.pagination`, the
/// `LeasePagination` every timeline of the account asks): a page it fetches decrypts over the lease owner's sources
/// (EI 1.20, 1.22). The runtime's own controller has its tests in FabricRuntimeTests; this one fails when the app role
/// builds its own controller over detached sources again, which classified every paged event `unknown` and asked for
/// no key.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct LeasePaginationCompositionTests {
    /// The user has been in a shared-history room since before Bob's message, this device received since before it was
    /// sent and no key backup exists, so the page that brings Bob's message, whose session never arrived, records
    /// `keyNotYetReceived` and records the key request of its session in the same commit (the request intent itself
    /// ends at once with no other own device to ask); detached sources record `unknown` and request nothing.
    @Test func pagedEventWithoutItsKeyIsClassifiedFromTheOwnersSources() async throws {
        // Arrange
        let room = try RoomId("!paged:fabric.test")
        let history = try EncryptedHistory(room: room)
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await history.place(in: scene, account: account.key)
        }
        open.scene.transport.answer(.get, "/_matrix/client/v3/rooms/\(room.rawValue)/messages", status: 200, body: history.page)
        let gap = try #require(try await history.gap(in: open.scene, account: open.account.key))
        await open.waitUntilOwned()

        // Act
        let result = await open.session.surface.pagination.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(50)))
        let reason = try await history.reason(in: open.scene, account: open.account.key)
        let session = history.session
        let keyRequests = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(KeyRequestsOfSession.all, session).first ?? 0
        }
        await open.close()

        // Assert
        #expect(result.paged)
        #expect(reason == .keyNotYetReceived)
        #expect(keyRequests == 1)
    }
}

/// A shared-history room the account's user and Bob joined, one message of the user's at the live end after a limited
/// sync (so a gap lies before it), and the `/messages` page that fills the gap: Bob's message encrypted by a Megolm
/// session the user never received.
private struct EncryptedHistory: Sendable {
    /// Bob.
    static let bob = try! UserId("@bob:fabric.test")

    /// The room.
    let room: RoomId
    /// The `/messages` answer as JSON text: Bob's encrypted message, with no `end`, so the page reaches the room's start.
    let page: String
    /// Bob's message.
    let paged: EventId
    /// The Megolm session ID of Bob's message.
    let session: String

    /// The history of `room`.
    init(room: RoomId) throws {
        self.room = room
        paged = try EventId("$paged-encrypted")
        let outbound = try Megolm.newOutbound()
        session = outbound.sessionId.value
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "never readable"], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(outbound, payload.encoded())
        let content = EncryptedEventContent(
            payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try FabricCore.MegolmSessionId(outbound.sessionId.value))))
        let event: JSONValue = .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(paged.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(Self.bob.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.encrypted"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_200_000)))),
                JSONObject.Member(key: "content", value: content.jsonValue()),
            ]))
        let answer: JSONValue = ["start": "paged-p0", "chunk": .array([event])]
        page = String(decoding: answer.encoded(), as: UTF8.self)
    }

    /// Joins the room with its state, places the user's message after a limited sync, and records that this device has
    /// received since 1,000 ms, as an earlier owner of `account` would have before the app launches.
    func place(in scene: AppScene, account: AccountKey) async throws {
        let room = self.room
        let owner = AppScene.me
        var state = [
            try AppScene.event(#"{"event_id":"$paged-create","type":"m.room.create","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room),
            try AppScene.event(#"{"event_id":"$paged-name","type":"m.room.name","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"name":"Paged"}}"#, in: room),
            try AppScene.event(
                #"{"event_id":"$paged-visibility","type":"m.room.history_visibility","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#,
                in: room),
        ]
        for (index, user) in [owner, Self.bob].enumerated() {
            state.append(
                try AppScene.event(
                    #"{"event_id":"$paged-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: owner)
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
        guard
            case .valid(let live, let raw) = try AppScene.event(
                #"{"event_id":"$paged-live","type":"m.room.message","sender":"\#(owner.rawValue)","origin_server_ts":1700000300000,"content":{"msgtype":"m.text","body":"live"}}"#,
                in: room)
        else {
            throw EncryptedHistoryError.undecodable
        }
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken("paged-p0"), requestedLimit: try TimelineLimit(1), since: try SyncToken("paged-s0"), epoch: 1)
        let merged = try ServerOrderedBatch(room: room, events: [BatchEvent(live, raw: raw.bytes)], arrival: .liveSync, edges: .sync(edges))
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        try await scene.writeAsOwner(of: account, projections: true, origin: origin) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: merged.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(merged, at: .liveEnd, evidence: evidence, in: &txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a live-end merge found no site"))
                }
            }
        }
        try await scene.writeAsOwner(of: account, projections: false) { txn throws(StoreFailure) in
            try txn.execute(DeviceSinceStatement.set, Int64(1_000), effect: .bookkeeping)
        }
    }

    /// The gap before the user's message.
    func gap(in scene: AppScene, account: AccountKey) async throws -> GapID? {
        let room = self.room
        let gaps = try await scene.read(account) { snapshot throws(StoreFailure) in try snapshot.query(MainGapsOfRoom.all, room.rawValue) }
        return try gaps.first.map { try GapID($0) }
    }

    /// The undecryptable reason recorded for Bob's message; `nil` when it has none.
    func reason(in scene: AppScene, account: AccountKey) async throws -> UndecryptableReason? {
        let paged = self.paged
        return try await scene.read(account) { snapshot throws(StoreFailure) -> UndecryptableReason? in
            guard case .interned(let reference) = try snapshot.lookup(paged),
                case .undecryptable(let reason) = try DecryptedPayloadReader().read(reference.nid, in: snapshot)
            else {
                return nil
            }
            return reason
        }
    }
}

/// Why the history could not be built.
private enum EncryptedHistoryError: Error {
    /// A test event did not decode.
    case undecodable
}

/// Sets `identity_binding.device_since`, the instant since which this device has received room keys.
private enum DeviceSinceStatement: StoreStatement {
    /// The update.
    case set

    /// Milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { SchemaModuleID("account") }
}

/// The gap items of a room's main timeline, in timeline order.
private enum MainGapsOfRoom: StoreQuery {
    /// By room ID.
    case all

    /// The room ID.
    typealias Bindings = String
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.gap_id FROM timeline_item AS i
        JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ?1 AND s.role = 1 AND i.gap_id IS NOT NULL ORDER BY i.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the key requests of one Megolm session, in any state (EI 1.22: one row per session).
private enum KeyRequestsOfSession: StoreQuery {
    /// Every request of the session.
    case all

    /// The session ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM key_request WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

extension OpenWindow {
    /// Returns once this process owns the account (the launch only waits for the runtime to start), so history is owner
    /// work this process does; the suite's time limit ends a wait for ownership that never comes.
    func waitUntilOwned() async {
        guard let coordinator = composition.process?.runtime.coordinator else {
            return
        }
        let changes = coordinator.stateChanges()
        guard await coordinator.runtime(of: account.key) == nil else {
            return
        }
        for await change in changes where change.account == account.key {
            if case .owning = change.state {
                return
            }
        }
    }
}

extension PaginationResult {
    /// Whether the demand fetched and placed pages.
    fileprivate var paged: Bool {
        if case .paged = self {
            return true
        }
        return false
    }
}
