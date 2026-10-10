import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Synchronization
import Testing

/// The lease's thread loader (`AccountRuntime.threadLoader`, which the app's threads panel keeps through
/// `LeaseThreads`): a thread-list page commits its roots through the lease's writer, unplaced, with the summary of the
/// reply bundled in each, and an encrypted root is classified from the owner's sources, as a timeline page is (EI
/// 1.20, 1.22). Before this wiring nothing in the app built a thread loader, so the panel never asked the server.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct LeaseThreadListDecryptionTests {
    /// Alice has been in a shared-history room since before Bob's thread started, this device received before it, and
    /// no key backup exists. The page holds Bob's encrypted root, whose session never arrived, with its plaintext
    /// reply bundled: the root is stored unplaced, records `keyNotYetReceived` and asks Bob's devices for its key, and
    /// the thread's summary names the reply.
    @Test func threadListRootWithoutItsKeyIsStoredAndClassifiedFromTheOwnersSources() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .app)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = Task { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let room = try RoomId("!threads:fabric.test")
        let thread = try ThreadListHistory(room: room, owner: account.userId)
        try await thread.join(through: owner)
        let server = ThreadListServer(page: thread.page)
        let loader = owner.threadLoader(sender: server, time: unit.environment.time)

        // Act
        let page = try await loader.threadList(of: room, from: nil, trace: .random())
        let stored = try await thread.stored(through: owner)
        let keyRequests = try await owner.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(ThreadKeyRequestCount.all, RequestKeyKind.id.rawValue).first ?? 0
        }.value
        let requests = server.requests
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(requests == 1)
        #expect(page == ThreadListPage(roots: [thread.root], next: nil))
        #expect(stored.placement == .unplaced)
        #expect(stored.reason == .keyNotYetReceived)
        #expect(stored.latestReply == thread.reply)
        #expect(keyRequests == 1)
    }
}

/// A shared-history room Alice and Bob joined, and the thread-list page of it: Bob's root encrypted by a Megolm session
/// Alice never received, with Bob's plaintext reply bundled in its `unsigned.m.relations`.
private struct ThreadListHistory: Sendable {
    /// Bob.
    static let bob = try! UserId("@bob:fabric.test")

    /// The room.
    let room: RoomId
    /// The account's user.
    let owner: UserId
    /// The `/threads` answer, without `next_batch`.
    let page: JSONValue
    /// Bob's root.
    let root: EventId
    /// Bob's reply.
    let reply: EventId

    /// The thread of `room` for `owner`.
    init(room: RoomId, owner: UserId) throws {
        self.room = room
        self.owner = owner
        root = try EventId("$thread-root")
        reply = try EventId("$thread-reply")
        let session = try Megolm.newOutbound()
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "never readable"], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(session, payload.encoded())
        let content = EncryptedEventContent(
            payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try FabricCore.MegolmSessionId(session.sessionId.value))))
        let latest: JSONValue = .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(reply.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(Self.bob.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.message"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_300_000)))),
                JSONObject.Member(
                    key: "content",
                    value: [
                        "msgtype": "m.text", "body": "a reply",
                        "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true],
                    ]),
            ]))
        let event: JSONValue = .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(Self.bob.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.encrypted"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_200_000)))),
                JSONObject.Member(key: "content", value: content.jsonValue()),
                JSONObject.Member(
                    key: "unsigned",
                    value: ["m.relations": ["m.thread": ["latest_event": latest, "count": 1, "current_user_participated": false]]]),
            ]))
        page = ["chunk": .array([event])]
    }

    /// Joins the room with its state and records that this device has received since 1,000 ms, through the lease's
    /// writer.
    func join(through runtime: AccountRuntime) async throws {
        let room = self.room
        let owner = self.owner
        var state = [
            try Self.event(#"{"event_id":"$threads-create","type":"m.room.create","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room),
            try Self.event(#"{"event_id":"$threads-visibility","type":"m.room.history_visibility","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#, in: room),
        ]
        for (index, user) in [owner, Self.bob].enumerated() {
            state.append(
                try Self.event(
                    #"{"event_id":"$threads-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: owner)
        _ = try await runtime.writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
            try txn.execute(UnitDeviceSince.set, Int64(1_000), effect: .bookkeeping)
        }
    }

    /// What the store holds of the root.
    func stored(through runtime: AccountRuntime) async throws -> StoredThreadRoot {
        let root = self.root
        return try await runtime.readers.read { snapshot throws(StoreFailure) -> StoredThreadRoot in
            guard case .interned(let reference) = try snapshot.lookup(root), try snapshot.query(RootRowProbe.events, reference.nid.value).first == 1 else {
                return StoredThreadRoot(placement: .notStored, reason: nil, latestReply: nil)
            }
            let placement: RootPlacement = try snapshot.query(RootRowProbe.items, reference.nid.value).first == 0 ? .unplaced : .placed
            let reason: UndecryptableReason? =
                if case .undecryptable(let reason) = try DecryptedPayloadReader().read(reference.nid, in: snapshot) { reason } else { nil }
            let latest: EventId? =
                if case .summary(let summary) = try RelationsRead.threadSummary(of: root, in: snapshot) { summary.latest } else { nil }
            return StoredThreadRoot(placement: placement, reason: reason, latestReply: latest)
        }.value
    }

    /// An event of `room` decoded from JSON text.
    private static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }
}

/// What the store holds of a thread-list root.
private struct StoredThreadRoot: Sendable {
    /// Whether and where it is stored.
    let placement: RootPlacement
    /// Why it is undecryptable; `nil` when it has no reason recorded.
    let reason: UndecryptableReason?
    /// Its thread summary's latest reply; `nil` without a summary.
    let latestReply: EventId?
}

/// Whether a root is stored, and whether a sequence of its room places it.
private enum RootPlacement: Sendable, Equatable {
    /// No `event` row.
    case notStored
    /// Stored, in no sequence (DC 3.3).
    case unplaced
    /// Stored and placed.
    case placed
}

/// Counts a root's `event` rows and `timeline_item` rows.
private enum RootRowProbe: StoreQuery {
    /// Its `event` rows.
    case events
    /// The timeline items that place it.
    case items

    /// The event integer.
    typealias Bindings = Int64
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .events: "SELECT count(*) FROM event WHERE event_nid = ?1"
        case .items: "SELECT count(*) FROM timeline_item WHERE event_nid = ?1"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A homeserver that answers every `/threads` request with one scripted page and refuses everything else.
private final class ThreadListServer: RequestSender {
    /// The page.
    private let page: JSONValue
    /// The `/threads` requests answered.
    private let answered = Mutex(0)

    /// A server answering `page`.
    init(page: JSONValue) {
        self.page = page
    }

    /// The `/threads` requests answered so far.
    var requests: Int {
        answered.withLock { $0 }
    }

    /// Answers `/threads` with the page.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getThreadRoots else {
            throw .rejected(.unrecognized, status: 404)
        }
        answered.withLock { $0 += 1 }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(page.encoded())))
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// Counts the intents of one kind, in any state.
private enum ThreadKeyRequestCount: StoreQuery {
    /// Every row of the kind.
    case all

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ?" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
