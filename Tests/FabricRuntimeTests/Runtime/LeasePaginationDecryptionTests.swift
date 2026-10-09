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

/// The lease's pagination controller (`AccountRuntime.paginationController`, which the app's `LeasePagination` and the
/// host's `paginate` line keep): an encrypted event a timeline pages into a gap is classified from the owner's sources,
/// as sync and the notification gap fill classify it (EI 1.20, 1.22). The app's controller once decrypted over detached
/// sources, so such an event was `unknown`, got no key request, and re-paging overwrote the reason sync had recorded.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct LeasePaginationDecryptionTests {
    /// Alice has been in a shared-history room since before Bob's message, this device received before it was sent,
    /// and no key backup exists, so a page that brings Bob's message whose session never arrived records
    /// `keyNotYetReceived` and asks Bob's devices for the key; detached sources answer `unknown` and ask for nothing.
    @Test func pagedEventWithoutItsKeyIsClassifiedFromTheOwnersSources() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .app)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = Task { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let room = try RoomId("!paged:fabric.test")
        let history = try PagedHistory(room: room, owner: account.userId)
        try await history.place(through: owner)
        let gap = try #require(try await history.gap(through: owner))
        let server = PagedHistoryServer(page: history.page)
        let controller = owner.paginationController(sender: server, time: unit.environment.time)

        // Act
        let result = await controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(50)))
        let reason = try await history.reason(through: owner)
        let keyRequests = try await owner.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(KeyRequestCount.all, RequestKeyKind.id.rawValue).first ?? 0
        }.value
        let pages = server.pages
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(pages == 1)
        #expect(result.paged)
        #expect(reason == .keyNotYetReceived)
        #expect(keyRequests == 1)
    }
}

/// A shared-history room Alice and Bob joined, one message of Alice's at the live end after a limited sync (so a gap
/// lies before it), and the page that fills the gap: Bob's message encrypted by a Megolm session Alice never received.
private struct PagedHistory: Sendable {
    /// Bob.
    static let bob = try! UserId("@bob:fabric.test")

    /// The room.
    let room: RoomId
    /// The account's user.
    let owner: UserId
    /// The `/messages` answer: Bob's encrypted message, with no `end`, so the page reaches the room's start.
    let page: JSONValue
    /// Bob's message.
    let paged: EventId

    /// The history of `room` for `owner`.
    init(room: RoomId, owner: UserId) throws {
        self.room = room
        self.owner = owner
        paged = try EventId("$paged-encrypted")
        let session = try Megolm.newOutbound()
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "never readable"], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(session, payload.encoded())
        let content = EncryptedEventContent(
            payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try FabricCore.MegolmSessionId(session.sessionId.value))))
        let event: JSONValue = .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(paged.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(Self.bob.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.encrypted"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_200_000)))),
                JSONObject.Member(key: "content", value: content.jsonValue()),
            ]))
        page = ["start": "paged-p0", "chunk": .array([event])]
    }

    /// Joins the room with its state, places Alice's message after a limited sync, and records that this device has
    /// received since 1,000 ms, all through the lease's writer.
    func place(through runtime: AccountRuntime) async throws {
        let room = self.room
        let owner = self.owner
        var state = [
            try Self.event(#"{"event_id":"$paged-create","type":"m.room.create","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room),
            try Self.event(#"{"event_id":"$paged-visibility","type":"m.room.history_visibility","state_key":"","sender":"@bob:fabric.test","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#, in: room),
        ]
        for (index, user) in [owner, Self.bob].enumerated() {
            state.append(
                try Self.event(
                    #"{"event_id":"$paged-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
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
        }
        let live = try Self.batchEvent(
            #"{"event_id":"$paged-live","type":"m.room.message","sender":"\#(owner.rawValue)","origin_server_ts":1700000300000,"content":{"msgtype":"m.text","body":"live"}}"#,
            in: room)
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken("paged-p0"), requestedLimit: try TimelineLimit(1), since: try SyncToken("paged-s0"), epoch: 1)
        let merged = try ServerOrderedBatch(room: room, events: [live], arrival: .liveSync, edges: .sync(edges))
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await runtime.writer.write(origin, context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: merged.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(merged, at: .liveEnd, evidence: evidence, in: &txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a live-end merge found no site"))
                }
            }
        }
        _ = try await runtime.writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try txn.execute(UnitDeviceSince.set, Int64(1_000), effect: .bookkeeping)
        }
    }

    /// The gap before Alice's message.
    func gap(through runtime: AccountRuntime) async throws -> GapID? {
        let room = self.room
        let items = try await runtime.readers.read { snapshot throws(StoreFailure) in try snapshot.query(MainItemsProbe.ofRoom, room.rawValue) }.value
        return try items.first { $0.gap != nil }?.gap.map { try GapID($0) }
    }

    /// The undecryptable reason recorded for Bob's message; `nil` when it has none.
    func reason(through runtime: AccountRuntime) async throws -> UndecryptableReason? {
        let paged = self.paged
        return try await runtime.readers.read { snapshot throws(StoreFailure) -> UndecryptableReason? in
            guard case .interned(let reference) = try snapshot.lookup(paged),
                case .undecryptable(let reason) = try DecryptedPayloadReader().read(reference.nid, in: snapshot)
            else {
                return nil
            }
            return reason
        }.value
    }

    /// An event of `room` decoded from JSON text.
    private static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }

    /// The batch form DC merges of an event given as JSON text.
    private static func batchEvent(_ json: String, in room: RoomId) throws -> BatchEvent {
        guard case .valid(let event, let raw) = try event(json, in: room) else {
            throw PagedHistoryError.undecodable
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why the history could not be built.
private enum PagedHistoryError: Error {
    /// A test event did not decode.
    case undecodable
}

/// A homeserver that answers every `/messages` request with one scripted page and refuses everything else.
private final class PagedHistoryServer: RequestSender {
    /// The page.
    private let page: JSONValue
    /// The `/messages` requests answered.
    private let answered = Mutex(0)

    /// A server answering `page`.
    init(page: JSONValue) {
        self.page = page
    }

    /// The `/messages` requests answered so far.
    var pages: Int {
        answered.withLock { $0 }
    }

    /// Answers `/messages` with the page.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getRoomEvents else {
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
private enum KeyRequestCount: StoreQuery {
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

extension PaginationResult {
    /// Whether the demand fetched and placed pages.
    fileprivate var paged: Bool {
        if case .paged = self {
            return true
        }
        return false
    }
}
