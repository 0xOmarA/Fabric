import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Foundation
import Synchronization

/// An account store with `RelationsIndex` registered, and the writes the projection's inputs come from:
/// storing events the way DC's ingest does (the received bytes if absent, marking `timeline` at the
/// event, then `RedactionCascade.settle`), decryption results, and outgoing reactions and edits.
///
/// Every helper commits one fenced transaction, so the projection runs exactly as in production; reads go
/// through `RelationsRead` on a reader snapshot.
struct RelationsFixture {
    /// The user whose reactions and threads are the user's own.
    static let alice = UserID.make("@alice:fabric.test")
    /// Another user.
    static let bob = UserID.make("@bob:fabric.test")
    /// A third user.
    static let carol = UserID.make("@carol:fabric.test")

    /// The store.
    let schema: SchemaFixture
    /// The writer, with the relations index registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registry, for the audit.
    let registry: ProjectionRegistry
    /// The decrypted payloads the plaintext source serves.
    let plaintexts: TestPlaintexts
    /// The room version whose redaction rules apply.
    let rules: RoomVersionRules
    /// The commit counter written into `event.first_commit`.
    private let commits = CommitCounter()

    /// A fresh store whose relations index belongs to `alice`.
    static func make(rules: RoomVersionRules = KnownRoomVersion.v11.rules) async throws -> RelationsFixture {
        let schema = try SchemaFixture.fresh()
        let plaintexts = TestPlaintexts()
        let registry = try ProjectionRegistry([RelationsIndex(ownUser: alice, plaintext: plaintexts)])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: ChangeFeed())
        return RelationsFixture(
            schema: schema, writer: writer, readers: try schema.readers(), registry: registry, plaintexts: plaintexts, rules: rules)
    }

    /// Stores `events` in `room` in one transaction, in order, then settles their redactions.
    @discardableResult
    func store(_ events: [TestEvent], in room: RoomId) async throws -> CommitRecord {
        let commit = commits.next()
        let rules = rules
        return try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for event in events {
                let reference = try txn.intern(event.id, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                try txn.execute(
                    TestEventInsert.ifAbsent,
                    Parameters(
                        reference.nid, roomNid, sender, event.type, event.stateKey, event.timestamp, event.raw, Int64(event.raw.count),
                        commit),
                    effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
            }
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(stored: events.map(\.id), room: room, rules: rules, in: &txn)
        }.record
    }

    /// Records `content` as the decrypted payload of `event` and marks `decryption` at it.
    func decrypt(_ event: EventId, in room: RoomId, type: String, content: JSONValue, version: UInt8 = 1) async throws {
        plaintexts.set(event, DecryptedRelationContent(type: type, content: RawJSON(bytes: content.encoded()), version: [version]))
        try await mark(.decryption, event: event, in: room)
    }

    /// Marks `kind` at `.event(room, event)` without changing a row, as a writer of that input does.
    func mark(_ kind: InputKind, event: EventId, in room: RoomId) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                return
            }
            try txn.execute(TestTouch.event, reference.nid, effect: .changes([kind: [.event(room, event)]]))
        }
    }

    /// Records an outgoing reaction of the user to `target`, marking `outgoing` at the target.
    func queueReaction(_ transaction: String, key: String, to target: EventId, in room: RoomId) async throws {
        let content: JSONValue = ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": .string(key)]]
        try await queue(transaction, kind: 3, content: content, target: target, in: room)
    }

    /// Records an outgoing edit of the user to `target`, marking `outgoing` at the target.
    func queueEdit(_ transaction: String, of target: EventId, body: String, in room: RoomId) async throws {
        let content: JSONValue = [
            "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
            "m.relates_to": ["rel_type": "m.replace", "event_id": .string(target.rawValue)],
        ]
        try await queue(transaction, kind: 4, content: content, target: target, in: room)
    }

    /// Records the user's outgoing poll response to `poll` choosing `selections` (kind 12, sync version 13), queued, or
    /// failed when `failed`.
    func queuePollVote(_ transaction: String, _ selections: [String], to poll: EventId, in room: RoomId, failed: Bool = false) async throws {
        let content: JSONValue = [
            "m.relates_to": ["rel_type": "m.reference", "event_id": .string(poll.rawValue)],
            "org.matrix.msc3381.poll.response": ["answers": .array(selections.map { .string($0) })],
        ]
        try await queue(transaction, kind: 12, content: content, target: poll, in: room)
        guard failed else {
            return
        }
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.execute(TestOutgoingFail.item, transaction, effect: .changes([.outgoing: [.room(room), .event(room, poll)]]))
        }
    }

    /// Deletes an outgoing item, marking `outgoing` at its target; `alongside` are stored in the same
    /// transaction, as reconciliation stores the real event (DC 12.6).
    func unqueue(_ transaction: String, target: EventId, in room: RoomId, alongside events: [TestEvent] = []) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try txn.execute(TestOutgoingDelete.item, transaction, effect: .changes([.outgoing: [.room(room), .event(room, target)]]))
        }
        if !events.isEmpty {
            try await store(events, in: room)
        }
    }

    /// Appends thread replies of a sync batch to their threads.
    func appendLive(_ replies: [ThreadLiveReply], room: RoomId, nextBatch: String, liveGapSequence: Int64) async throws {
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken(nextBatch), liveGapSequence: liveGapSequence)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive(replies, batch: batch, in: &txn)
        }
    }

    /// Places `events` in the room's main sequence at consecutive keys from `start`, marking each.
    func place(_ events: [EventId], in room: RoomId, from start: Int64) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestSequenceInsert.main, roomNid, effect: .bookkeeping)
            for (offset, event) in events.enumerated() {
                guard case .interned(let reference) = try txn.lookup(event) else {
                    continue
                }
                try txn.execute(
                    TestItemInsert.event, Parameters(roomNid, TestOrderKey.bytes(major: start + Int64(offset)), reference.nid),
                    effect: .changes([.timeline: [.room(room), .event(room, event)]]))
            }
        }
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The audit of `rooms`: every stored row against the digest of a rebuild.
    func audit(_ rooms: [RoomId]) async throws -> ProjectionAuditReport {
        try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room))
    }

    /// Records an outgoing item.
    private func queue(_ transaction: String, kind: Int64, content: JSONValue, target: EventId, in room: RoomId) async throws {
        let txnID = try TransactionId(transaction)
        _ = try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let targetNid = try txn.intern(target, receivedIn: roomNid).nid
            let sealed = try txn.seal(content.encoded(), column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(txnID))
            try txn.execute(
                TestOutgoingInsert.item, Parameters(transaction, roomNid, kind, targetNid, sealed.bytes),
                effect: .changes([.outgoing: [.room(room), .event(room, target)]]))
        }
    }
}

/// The commit numbers a fixture writes into `event.first_commit`, one per `store` call.
private final class CommitCounter: Sendable {
    /// The last number handed out.
    private let value = Mutex<Int64>(0)

    /// The next number.
    func next() -> Int64 {
        value.withLock { current in
            current += 1
            return current
        }
    }
}

/// The decrypted payloads a test has recorded, served from memory and keyed by event ID.
final class TestPlaintexts: RelationPlaintextSource {
    /// The payloads.
    private let payloads = Mutex<[EventId: DecryptedRelationContent]>([:])

    /// Records a payload.
    func set(_ event: EventId, _ payload: DecryptedRelationContent) {
        payloads.withLock { $0[event] = payload }
    }

    /// The payload of `event` as the transaction resolves its ID.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        guard case .interned(let id) = try txn.identifier(of: event) else {
            return .notDecrypted
        }
        return payload(of: id)
    }

    /// The payload of `event` as the snapshot resolves its ID.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        guard case .interned(let id) = try snapshot.identifier(of: event) else {
            return .notDecrypted
        }
        return payload(of: id)
    }

    /// The recorded payload of `id`.
    private func payload(of id: EventId) -> RelationPlaintext {
        payloads.withLock { $0[id] }.map(RelationPlaintext.decrypted) ?? .notDecrypted
    }
}

/// One event a test stores, with the exact bytes it is stored as.
struct TestEvent: Sendable {
    /// What the event is.
    enum Kind: Sendable {
        /// Any event.
        case plain
        /// An `m.room.redaction` of this target.
        case redaction(EventId)
    }

    /// The event ID.
    let id: EventId
    /// The type.
    let type: String
    /// The sender.
    let sender: UserId
    /// `origin_server_ts`.
    let timestamp: Int64
    /// The state key of a state event.
    let stateKey: String?
    /// What the event is.
    let kind: Kind
    /// The stored bytes.
    let raw: [UInt8]

    /// An event of `type` with `content` and optional `unsigned`.
    init(
        _ id: String, type: String = "m.room.message", sender: UserId = RelationsFixture.bob, timestamp: Int64 = 1_000,
        stateKey: String? = nil, content: JSONValue, unsigned: JSONValue? = nil, kind: Kind = .plain
    ) {
        self.id = EventID.make(id)
        self.type = type
        self.sender = sender
        self.timestamp = timestamp
        self.stateKey = stateKey
        self.kind = kind
        var members: [JSONObject.Member] = [
            .init(key: "event_id", value: .string(self.id.rawValue)), .init(key: "type", value: .string(type)),
            .init(key: "sender", value: .string(sender.rawValue)), .init(key: "origin_server_ts", value: .number(JSONNumber(timestamp))),
            .init(key: "content", value: content),
        ]
        if let stateKey {
            members.append(.init(key: "state_key", value: .string(stateKey)))
        }
        if let unsigned {
            members.append(.init(key: "unsigned", value: unsigned))
        }
        raw = JSONValue.object(JSONObject(members: members)).encoded()
    }

    /// A text message.
    static func message(_ id: String, _ body: String, sender: UserId = RelationsFixture.bob, timestamp: Int64 = 1_000, unsigned: JSONValue? = nil)
        -> TestEvent
    {
        TestEvent(id, sender: sender, timestamp: timestamp, content: ["msgtype": "m.text", "body": .string(body)], unsigned: unsigned)
    }

    /// An edit of `target` whose new body is `body`.
    static func edit(_ id: String, of target: String, _ body: String, sender: UserId = RelationsFixture.bob, timestamp: Int64) -> TestEvent {
        TestEvent(
            id, sender: sender, timestamp: timestamp,
            content: [
                "msgtype": "m.text", "body": .string("* \(body)"), "m.new_content": ["msgtype": "m.text", "body": .string(body)],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(EventID.make(target).rawValue)],
            ])
    }

    /// A reaction to `target` with `key`.
    static func reaction(_ id: String, to target: String, key: String, sender: UserId, timestamp: Int64 = 1_000) -> TestEvent {
        TestEvent(
            id, type: "m.reaction", sender: sender, timestamp: timestamp,
            content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(EventID.make(target).rawValue), "key": .string(key)]])
    }

    /// A thread reply to `root`.
    static func threadReply(_ id: String, root: String, _ body: String, sender: UserId = RelationsFixture.bob, timestamp: Int64 = 1_000)
        -> TestEvent
    {
        TestEvent(
            id, sender: sender, timestamp: timestamp,
            content: [
                "msgtype": "m.text", "body": .string(body),
                "m.relates_to": ["rel_type": "m.thread", "event_id": .string(EventID.make(root).rawValue)],
            ])
    }

    /// A redaction of `target` (in `content`, room versions 11 and later, and at the top level for older
    /// versions through `topLevel`).
    static func redaction(_ id: String, of target: String, sender: UserId = RelationsFixture.bob, timestamp: Int64 = 1_000) -> TestEvent {
        let targetID = EventID.make(target)
        return TestEvent(
            id, type: "m.room.redaction", sender: sender, timestamp: timestamp, content: ["redacts": .string(targetID.rawValue)],
            kind: .redaction(targetID))
    }
}

/// Event IDs from short test names.
enum EventID {
    /// `$<name>`.
    static func make(_ name: String) -> EventId {
        guard let id = try? EventId("$\(name)") else {
            preconditionFailure("test event names are valid event IDs")
        }
        return id
    }
}

/// User IDs from test literals.
enum UserID {
    /// The user ID `text`.
    static func make(_ text: String) -> UserId {
        guard let id = try? UserId(text) else {
            preconditionFailure("test user IDs are valid")
        }
        return id
    }
}

/// Room IDs from short test names.
enum RoomID {
    /// `!<name>:fabric.test`.
    static func make(_ name: String) -> RoomId {
        guard let id = try? RoomId("!\(name):fabric.test") else {
            preconditionFailure("test room names are valid room IDs")
        }
        return id
    }
}

/// `OrderKey` bytes of a major with no fraction (DC 7.1).
enum TestOrderKey {
    /// 8 bytes big-endian of `major` with the sign bit flipped.
    static func bytes(major: Int64) -> [UInt8] {
        let flipped = UInt64(bitPattern: major) ^ (1 << 63)
        return (0..<8).reversed().map { UInt8(truncatingIfNeeded: flipped >> (UInt64($0) * 8)) }
    }
}

/// Inserts one event the way DC's writers store it: the received bytes, unless the event is stored.
private enum TestEventInsert: StoreStatement {
    /// The insert.
    case ifAbsent

    /// event, room, sender, type, state key, timestamp, bytes, size, first commit.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, String?, Int64, [UInt8], Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?, ?, ?, ?, ?, ?, 1, 1, NULL, ?, ?, 1, ?, 2)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A write that changes no value, to carry a dirty mark.
private enum TestTouch: StoreStatement {
    /// Touches one event row.
    case event

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "UPDATE event SET decode = decode WHERE event_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records an outgoing item whose target is a stored event.
private enum TestOutgoingInsert: StoreStatement {
    /// The insert.
    case item

    /// transaction, room, kind, target, sealed content.
    typealias Bindings = Parameters<String, RoomNid, Int64, EventNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn,
                              thread_root_nid, content, phase, progress, failure, event_nid, created_commit)
        VALUES (?, x'00', ?, (SELECT count(*) FROM outgoing), ?, 2, ?, NULL, NULL, ?, 1, NULL, NULL, NULL, 7)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Marks an outgoing item failed (phase 7).
private enum TestOutgoingFail: StoreStatement {
    /// The update.
    case item

    /// The transaction.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE outgoing SET phase = 7, failure = '{}' WHERE txn_id = ?" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes an outgoing item.
private enum TestOutgoingDelete: StoreStatement {
    /// The delete.
    case item

    /// The transaction ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM outgoing WHERE txn_id = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Creates a room's main sequence once; the room's integer doubles as the sequence ID.
private enum TestSequenceInsert: StoreStatement {
    /// The insert.
    case main

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        "INSERT OR IGNORE INTO timeline_sequence (sequence_id, room_nid, role, membership_epoch, created_commit) VALUES (?1, ?1, 1, 1, 1)"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts an event item of a main sequence.
private enum TestItemInsert: StoreStatement {
    /// The insert.
    case event

    /// sequence, key, event.
    typealias Bindings = Parameters<RoomNid, [UInt8], EventNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        VALUES (?, ?, 1, ?, NULL, NULL, 1)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
