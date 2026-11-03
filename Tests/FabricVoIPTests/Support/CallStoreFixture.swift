import CryptoKit
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestTime
import FabricVoIP
import Foundation
import Synchronization

/// An account store of DC's `datacore` and `sync` modules plus `voip`, with `CallStateProjection` registered
/// and a later-stage probe that records what `CallStateReader.changes(in:)` reports in each transaction, the
/// way PN's ledger reads it.
///
/// Events are stored the way DC's ingest stores them (the received bytes, `timeline` marked at the event), so
/// the projection runs exactly as in production; reads go through a reader snapshot.
struct CallStoreFixture {
    /// The account's own user.
    static let alice = TestIDs.user("@alice:fabric.test")
    /// Another user.
    static let bob = TestIDs.user("@bob:fabric.test")
    /// A third user.
    static let carol = TestIDs.user("@carol:fabric.test")

    /// The writer, with the projection and the probe registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registry, for the audit.
    let registry: ProjectionRegistry
    /// What the probe saw, one entry per transaction that changed records.
    let probe: ChangeProbe

    /// A fresh store whose call state belongs to `alice`, in a folder of the test's scratch scope (the suite
    /// carries `.scratchDirectory`).
    static func make() async throws -> CallStoreFixture {
        let root = try TestScratch.newFolder(named: "voip")
        let store = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, SyncModule.self, VoIPModule.self])
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = FixedKeys()
        let probe = ChangeProbe(ownUser: alice)
        let registry = try ProjectionRegistry([CallStateProjection(ownUser: alice, plaintext: NoDecryptedCallPayloads()), probe])
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber)
            .acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        return CallStoreFixture(writer: writer, readers: readers, registry: registry, probe: probe)
    }

    /// Stores `events` in `room` in one transaction, marking `timeline` at each.
    func store(_ events: [StoredEvent], in room: RoomId) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for event in events {
                let reference = try txn.intern(event.id, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                try txn.execute(
                    TestEventInsert.ifAbsent,
                    Parameters(reference.nid, roomNid, sender, event.type, event.timestamp, event.raw, Int64(event.raw.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
            }
        }
    }

    /// Records `user`'s membership in `room`, marking `membership` at the room.
    func setMembership(_ user: UserId, _ membership: Membership, in room: RoomId) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let userNid = try txn.intern(user)
            try txn.execute(
                TestMemberUpsert.row, Parameters(roomNid, userNid, membership.rawValue),
                effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Replaces `event`'s stored bytes with its redacted form (content emptied) and marks `redactions` at it.
    func redact(_ event: StoredEvent, by redaction: EventId, in room: RoomId) async throws {
        let redacted = StoredEvent(id: event.id, type: event.type, sender: event.sender, timestamp: event.timestamp, content: [:])
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let target = try txn.intern(event.id, receivedIn: roomNid)
            let by = try txn.intern(redaction, receivedIn: roomNid)
            try txn.execute(
                TestRedaction.apply, Parameters(target.nid, redacted.raw, Int64(redacted.raw.count), by.nid),
                effect: .changes([.redactions: [.event(room, event.id)]]))
        }
    }

    /// The record of `call` in a reader snapshot.
    func record(_ call: CallKey) async throws -> Knowledge<CallRecord> {
        try await readers.read { snapshot throws(StoreFailure) in
            try CallStateReader(ownUser: Self.alice).record(call, in: snapshot)
        }.value
    }

    /// The account's active call at `now` on the homeserver clock, in a reader snapshot.
    func activeCall(at now: ServerInstant) async throws -> ActiveCallState {
        try await readers.read { snapshot throws(StoreFailure) in
            try CallStateReader(ownUser: Self.alice).activeCall(at: now, in: snapshot)
        }.value
    }

    /// The audit of `rooms`: stored rows against the digest of a rebuild.
    func audit(_ rooms: [RoomId]) async throws -> ProjectionAuditReport {
        try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room))
    }

    /// A commit context for tests, at one manual clock reading: the call projections compare instants of one
    /// fixture's commits, never the real clock's.
    private static var context: CommitContext {
        CommitContext(attention: .none, now: instant, receivedAt: instant)
    }

    /// The instant every commit of the fixtures is stamped with.
    private static let instant = ManualTimeSource().continuous.continuousInstant
}

/// A crossRoom-stage projection that records `CallStateReader.changes(in:)` of every transaction that marked
/// `callState`, as PN's ledger reads it one stage after the call projection.
final class ChangeProbe: Projection {
    /// `CallChangeProbe`.
    static let name = ProjectionName("CallChangeProbe")
    /// After the per-room stage.
    static let stage = ProjectionStage.crossRoom
    /// Call state.
    static let inputs: Set<InputKind> = [.callState]
    /// An output nothing reads.
    static let output = InputKind.notificationLedger

    /// The reader.
    private let reader: CallStateReader
    /// The changes of each transaction, in commit order.
    private let seen = Mutex<[[CallRecordChange]]>([])

    /// A probe for `ownUser`'s account.
    init(ownUser: UserId) {
        reader = CallStateReader(ownUser: ownUser)
    }

    /// The changes of every transaction so far.
    var transactions: [[CallRecordChange]] {
        seen.withLock { $0 }
    }

    /// Records the transaction's changes.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let changes = try reader.changes(in: txn)
        if !changes.isEmpty {
            seen.withLock { $0.append(changes) }
        }
    }

    /// Stores nothing.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// Stores nothing.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigest(bytes: [])
    }

    /// Stores nothing.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigest(bytes: [])
    }
}

/// One event a test stores, with the exact bytes it is stored as.
struct StoredEvent: Sendable {
    /// The event ID.
    let id: EventId
    /// The type.
    let type: String
    /// The sender.
    let sender: UserId
    /// `origin_server_ts`.
    let timestamp: Int64
    /// The stored bytes.
    let raw: [UInt8]

    /// An event of `type` with `content` and, when given, `unsigned.age`.
    init(id: EventId, type: String, sender: UserId, timestamp: Int64, content: JSONValue, age: Int64? = nil) {
        self.id = id
        self.type = type
        self.sender = sender
        self.timestamp = timestamp
        var members: [JSONObject.Member] = [
            .init(key: "event_id", value: .string(id.rawValue)), .init(key: "type", value: .string(type)),
            .init(key: "sender", value: .string(sender.rawValue)),
            .init(key: "origin_server_ts", value: .number(JSONNumber(timestamp))), .init(key: "content", value: content),
        ]
        if let age {
            members.append(.init(key: "unsigned", value: ["age": .number(JSONNumber(age))]))
        }
        raw = JSONValue.object(JSONObject(members: members)).encoded()
    }
}

/// A sealing key source holding one fixed key.
final class FixedKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// SHA-256 of a constant.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric voip tests".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        key.map(SealingKeyRead.available) ?? .unavailable(.locked)
    }
}

/// Inserts one event the way DC's writers store it.
private enum TestEventInsert: StoreStatement {
    /// The insert.
    case ifAbsent
    /// event, room, sender, type, timestamp, bytes, size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, Int64, [UInt8], Int64>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?, ?, ?, ?, NULL, ?, 1, 1, NULL, ?, ?, 1, 1, 2)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records one membership.
private enum TestMemberUpsert: StoreStatement {
    /// The upsert.
    case row
    /// room, user, membership code.
    typealias Bindings = Parameters<RoomNid, UserNid, Int64>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_member (room_nid, user_nid, user_id, membership)
        VALUES (?1, ?2, (SELECT user_id FROM user_ref WHERE user_nid = ?2), ?3)
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET membership = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Stores an event's redacted form.
private enum TestRedaction: StoreStatement {
    /// The update.
    case apply
    /// event, redacted bytes, size, redaction event.
    typealias Bindings = Parameters<EventNid, [UInt8], Int64, EventNid>
    /// The SQL.
    var sql: StaticString {
        "UPDATE event SET raw = ?2, raw_size = ?3, redaction = 2, redacted_by = ?4 WHERE event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
