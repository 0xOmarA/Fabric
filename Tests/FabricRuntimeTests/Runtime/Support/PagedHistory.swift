import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
import Synchronization

/// A shared-history room Alice and Bob joined, one message of Alice's at the live end after a limited sync (so a gap
/// lies before it), and the page that fills the gap: Bob's message encrypted by a Megolm session Alice never received.
struct PagedHistory: Sendable {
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
    /// The Megolm session of Bob's message, whose key request the page opens.
    let session: FabricCore.MegolmSessionId
    /// Every message of the page, oldest first.
    let pagedEvents: [EventId]
    /// Their sessions, in the same order.
    let pagedSessions: [FabricCore.MegolmSessionId]

    /// The history of `room` for `owner`: `messages` of Bob's, each encrypted by a session of its own that Alice never
    /// received, sent a millisecond apart, the first named `$paged-encrypted` (`paged`, `session`).
    init(room: RoomId, owner: UserId, messages: Int = 1) throws {
        self.room = room
        self.owner = owner
        var events: [JSONValue] = []
        var ids: [EventId] = []
        var sessions: [FabricCore.MegolmSessionId] = []
        for index in 0..<max(messages, 1) {
            let id = try EventId(index == 0 ? "$paged-encrypted" : "$paged-encrypted-\(index)")
            let outbound = try Megolm.newOutbound()
            let session = try FabricCore.MegolmSessionId(outbound.sessionId.value)
            let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "never readable"], "room_id": room.jsonValue()]
            let encryption = try Megolm.encrypt(outbound, payload.encoded())
            let content = EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: session)))
            events.append(
                .object(
                    JSONObject(members: [
                        JSONObject.Member(key: "event_id", value: .string(id.rawValue)),
                        JSONObject.Member(key: "room_id", value: room.jsonValue()),
                        JSONObject.Member(key: "sender", value: .string(Self.bob.rawValue)),
                        JSONObject.Member(key: "type", value: "m.room.encrypted"),
                        JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_200_000 + index)))),
                        JSONObject.Member(key: "content", value: content.jsonValue()),
                    ])))
            ids.append(id)
            sessions.append(session)
        }
        paged = ids[0]
        session = sessions[0]
        pagedEvents = ids
        pagedSessions = sessions
        page = ["start": "paged-p0", "chunk": .array(events.reversed())]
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

    /// The reason each of the page's messages reads as now, oldest first; `nil` for one with none.
    func reasons(through runtime: AccountRuntime) async throws -> [UndecryptableReason?] {
        let events = pagedEvents
        return try await runtime.readers.read { snapshot throws(StoreFailure) -> [UndecryptableReason?] in
            var reasons: [UndecryptableReason?] = []
            for event in events {
                guard case .interned(let reference) = try snapshot.lookup(event),
                    case .undecryptable(let reason) = try DecryptedPayloadReader().read(reference.nid, in: snapshot)
                else {
                    reasons.append(nil)
                    continue
                }
                reasons.append(reason)
            }
            return reasons
        }.value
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
enum PagedHistoryError: Error {
    /// A test event did not decode.
    case undecodable
}

/// A homeserver that answers every `/messages` request (or only those asking for `answeredLimit` events) with one
/// scripted page and every fetch by ID with the page's event of that ID (404 for any other), and refuses everything
/// else, or hands it to the server `forward(to:)` names (a runtime's silent homeserver, which holds its sync and other
/// requests unanswered).
final class PagedHistoryServer: RequestSender {
    /// The page.
    private let page: JSONValue
    /// The `limit` of the `/messages` requests answered; any when absent. Another request is handled as any other.
    private let answeredLimit: Int64?
    /// Where every other request goes; none refuses it.
    private let rest = Mutex<(any RequestSender)?>(nil)
    /// The `/messages` requests answered.
    private let answered = Mutex(0)
    /// The fetches by ID answered.
    private let fetched = Mutex(0)

    /// A server answering `page` to every `/messages` request, or only to those whose `limit` is `answeredLimit`.
    init(page: JSONValue, answeredLimit: Int64? = nil) {
        self.page = page
        self.answeredLimit = answeredLimit
    }

    /// The `/messages` requests answered so far.
    var pages: Int {
        answered.withLock { $0 }
    }

    /// The fetches by ID answered so far.
    var fetches: Int {
        fetched.withLock { $0 }
    }

    /// Hands every request other than the page and its fetches to `server` from now on.
    func forward(to server: any RequestSender) {
        rest.withLock { $0 = server }
    }

    /// Answers `/messages` with the page and a fetch by ID with the page's event of that ID.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let body: JSONValue
        switch E.operation {
        case .getRoomEvents where answeredLimit == nil || (endpoint as? GetRoomEvents)?.limit == answeredLimit:
            answered.withLock { $0 += 1 }
            body = page
        case .getOneRoomEvent:
            fetched.withLock { $0 += 1 }
            guard let fetch = endpoint as? GetOneRoomEvent, let event = event(fetch.eventId) else {
                throw .rejected(.notFound, status: 404)
            }
            body = event
        default:
            guard let server = rest.withLock({ $0 }) else {
                throw .rejected(.unrecognized, status: 404)
            }
            return try await server.send(endpoint, scope: scope, options: options)
        }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(body.encoded())))
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads of the page and its events go through `send`; every other read (a `/messages` request of another `limit`
    /// included) goes to the forwarded server, with its read options.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        switch E.operation {
        case .getRoomEvents where answeredLimit == nil || (endpoint as? GetRoomEvents)?.limit == answeredLimit, .getOneRoomEvent:
            return try await send(endpoint, scope: scope, options: options.base)
        default:
            guard let server = rest.withLock({ $0 }) else {
                return try await send(endpoint, scope: scope, options: options.base)
            }
            return try await server.read(endpoint, scope: scope, options: options)
        }
    }

    /// The page's event of `id`, when the page holds one.
    private func event(_ id: EventId) -> JSONValue? {
        guard case .object(let root) = page, case .array(let chunk)? = root["chunk"] else {
            return nil
        }
        return chunk.first { event in
            if case .object(let fields) = event, case .string(let eventId)? = fields["event_id"] { eventId == id.rawValue } else { false }
        }
    }
}
