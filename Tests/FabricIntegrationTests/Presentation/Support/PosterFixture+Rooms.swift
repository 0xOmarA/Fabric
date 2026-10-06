import CryptoKit
import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import Foundation

/// Rooms, placements and receipts written the way DC's writers write them, and the ledger's rows read back.
extension PosterFixture {
    /// Creates `room` with the user joined and complete members `members` plus the user.
    func createRoom(_ room: RoomId, members: [UserId]) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(PosterMetaInsert.joined, Parameters(nid, OwnMembership.joined.rawValue, Int64(1)), effect: .changes([.membership: [.room(room)]]))
            for user in [Self.me] + members {
                let userNid = try txn.intern(user)
                try txn.execute(PosterMemberInsert.joined, Parameters(nid, userNid, user.rawValue), effect: .changes([.membership: [.room(room)]]))
            }
            try txn.execute(PosterMemberCountWrite.present, Parameters(nid, Int64(members.count + 1)), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Places `events` at the live end in a live sync segment (a continuous window of 10 s).
    func sync(_ room: RoomId, _ events: [PosterEvent]) async throws {
        let origin = CommitOrigin.syncBatch(
            .random(), .incremental(.continuous(span: .seconds(10))), .final(index: 0),
            position: try SyncPositionDigest(bytes: Array(SHA256.hash(data: Data("s1".utf8)))))
        try await write(origin) { txn throws(StoreFailure) in
            let edges = SyncTimelineEdges(
                limited: .notLimited, prevBatch: nil, requestedLimit: try! TimelineLimit(1_000), since: try! SyncToken("s0"), epoch: 1)
            let batch = try! ServerOrderedBatch(room: room, events: events.map(\.batch), arrival: .liveSync, edges: .sync(edges))
            let evidence = ContinuityEvidence.ofSync(edges, eventCount: events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
            switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
            case .applied: return
            case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
            }
        }
    }

    /// Records the user's unthreaded `m.read` receipt at `event`.
    func receipt(_ room: RoomId, at event: EventId) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            let user = try txn.intern(Self.me)
            guard case .interned(let reference) = try txn.lookup(event), let key = try txn.query(PosterItemKeyQuery.ofEvent, reference.nid).first else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "receipt at an unplaced event"))
            }
            try txn.execute(PosterReceiptWrite.unthreaded, Parameters(nid, user, reference.nid, key), effect: .changes([.receipts: [.room(room)]]))
        }
    }

    /// Commits the ring re-alert deadline of a ringing call (`LedgerDeadlines` does it every 25 s of awake time).
    func reAlert(_ room: RoomId, call: String) async throws {
        let nid = try await roomNid(room)
        try await write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try ledger.deadlinesDue([.ringReAlert(room: nid, callId: call)], in: &txn)
        }
    }

    /// Every presented row with its request.
    func presented() async throws -> [PosterRow] {
        try await read { snapshot throws(StoreFailure) in
            try LedgerInspection.presented(in: snapshot).map { row throws(StoreFailure) in
                PosterRow(row: row, request: try LedgerInspection.request(of: row, in: snapshot))
            }
        }
    }

    /// The presented row of `identifier`.
    func row(_ identifier: NotificationIdentifier) async throws -> PresentedRow? {
        try await presented().first { $0.row.identifier == identifier }?.row
    }

    /// The identifier of `event`'s individual notification in `room`.
    func identifier(of event: EventId, in room: RoomId) async throws -> NotificationIdentifier {
        let roomNid = try await roomNid(room)
        let eventNid = try await read { snapshot throws(StoreFailure) -> EventNid in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "unknown event"))
            }
            return reference.nid
        }
        let match = try await presented().first { row in
            guard case .event(roomNid, eventNid)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return true
        }
        guard let match else {
            throw PosterFixtureError.notPresented
        }
        return match.row.identifier
    }

    /// The identifier of the ring lane's row (the tests ring one call at a time).
    func ringIdentifier() async throws -> NotificationIdentifier {
        guard let ring = try await presented().first(where: { $0.row.lane == .ringing }) else {
            throw PosterFixtureError.notPresented
        }
        return ring.row.identifier
    }

    /// The room integer of `room`.
    func roomNid(_ room: RoomId) async throws -> RoomNid {
        try await read { snapshot throws(StoreFailure) -> RoomNid in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "unknown room"))
            }
            return nid
        }
    }
}

/// One presented row with its decoded request.
struct PosterRow: Sendable {
    /// The row.
    let row: PresentedRow
    /// Its request while live.
    let request: PresentationRequest?
}

/// Why a fixture lookup failed.
enum PosterFixtureError: Error {
    /// No presented row has that subject.
    case notPresented
}

/// One event a test places, with the bytes a server would send.
struct PosterEvent: Sendable {
    /// Its ID.
    let id: EventId
    /// Its sender.
    let sender: UserId
    /// Its envelope type.
    let type: String
    /// Its content.
    let content: JSONValue

    /// A text message.
    static func text(_ id: String, from sender: UserId, _ body: String) -> PosterEvent {
        PosterEvent(id: try! EventId(id), sender: sender, type: "m.room.message", content: ["msgtype": "m.text", "body": .string(body)])
    }

    /// An edit (`m.replace`) of `target` to `body`.
    static func edit(_ id: String, from sender: UserId, of target: String, _ body: String) -> PosterEvent {
        PosterEvent(
            id: try! EventId(id), sender: sender, type: "m.room.message",
            content: [
                "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(target)],
            ])
    }

    /// An `m.call.invite` of version 1 with an audio offer.
    static func invite(_ id: String, from sender: UserId, call: String, lifetime: Int64 = 60_000) -> PosterEvent {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:0\r\na=sendrecv\r\n"
        return PosterEvent(
            id: try! EventId(id), sender: sender, type: "m.call.invite",
            content: [
                "call_id": .string(call), "version": "1", "party_id": "CALLER", "lifetime": .number(JSONNumber(lifetime)),
                "offer": ["type": "offer", "sdp": .string(sdp)],
            ])
    }

    /// An `m.call.hangup`.
    static func hangup(_ id: String, from sender: UserId, call: String) -> PosterEvent {
        PosterEvent(
            id: try! EventId(id), sender: sender, type: "m.call.hangup",
            content: ["call_id": .string(call), "version": "1", "party_id": "CALLER", "reason": "user_hangup"])
    }

    /// The batch form DC merges, received 1 s after it was sent.
    var batch: BatchEvent {
        let raw = JSONValue.object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(id.rawValue)), JSONObject.Member(key: "type", value: .string(type)),
                JSONObject.Member(key: "sender", value: .string(sender.rawValue)), JSONObject.Member(key: "origin_server_ts", value: 1_700_000_000_000),
                JSONObject.Member(key: "content", value: content), JSONObject.Member(key: "unsigned", value: ["age": 1_000]),
            ])
        ).encoded()
        return BatchEvent(
            id: id, sender: sender, type: try! EventType(type), category: .message, originTimestamp: ServerInstant(milliseconds: 1_700_000_000_000),
            decode: .valid, raw: raw)
    }
}

/// Inserts a joined room's `room_meta`: sealed live end, full state, complete members.
enum PosterMetaInsert: StoreStatement {
    /// The row.
    case joined

    /// Room, membership, epoch.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
                               state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit,
                               member_partial_reason, bootstrap, last_stream_commit, live_gap_seq)
        VALUES (?1, ?2, ?3, ?3, 1, NULL, 2, NULL, 0, 2, 0, NULL, 1, 0, 0)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts a joined member without a display name.
enum PosterMemberInsert: StoreStatement {
    /// The row.
    case joined

    /// Room, user, user ID.
    typealias Bindings = Parameters<RoomNid, UserNid, String>

    /// The SQL.
    var sql: StaticString {
        "INSERT OR REPLACE INTO room_member (room_nid, user_nid, user_id, membership, display_name, avatar_mxc, name_fold) VALUES (?1, ?2, ?3, 1, NULL, NULL, NULL)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a room's member count.
enum PosterMemberCountWrite: StoreStatement {
    /// The row.
    case present

    /// Room, count.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO room_member_count (room_nid, present) VALUES (?1, ?2)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the user's unthreaded `m.read` receipt.
enum PosterReceiptWrite: StoreStatement {
    /// The row.
    case unthreaded

    /// Room, user, event, resolved key.
    typealias Bindings = Parameters<RoomNid, UserNid, EventNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts, resolved_key,
                                        updated_commit)
        VALUES (?1, ?2, 1, 'm.read', 1, -1, ?3, NULL, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads an event's item key.
enum PosterItemKeyQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The key.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT order_key FROM timeline_item WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
