import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestTime
import Foundation

/// An account store with `RelationsIndex` registered that ingests events exactly as tuwunel served them.
///
/// It stands in for DC's sync ingest, which a later package owns: each served event is decoded with its
/// room as the container, stored as served unless already stored, with `timeline` marked at the event,
/// and the commit's events then go through `RedactionCascade.settle`, so the relations index sees the same
/// inputs as in production.
struct RelationsInteropStore {
    /// The writer, with the relations index registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registry, for the audit.
    let registry: ProjectionRegistry
    /// The clocks that stamp the store's commits; nothing advances them.
    let time: ManualTimeSource

    /// A fresh store whose own user is `ownUser`.
    static func make(ownUser: UserId) async throws -> RelationsInteropStore {
        let folder = try TestScratch.newFolder(named: "relations")
        let store = StoreLocation(root: FabricPaths(root: folder), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 7)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let registry = try ProjectionRegistry([RelationsIndex(ownUser: ownUser, plaintext: NoDecryptedPayloads())])
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        return RelationsInteropStore(writer: writer, readers: readers, registry: registry, time: ManualTimeSource())
    }

    /// Stores served events of `room`, in order, in one commit numbered `commit`.
    func ingest(_ served: [JSONView], room: RoomId, rules: RoomVersionRules, commit: Int64) async throws {
        let events = try served.map { view in StoredServedEvent(event: try TimelineEvent(json: view, room: .container(room)), raw: view.raw) }
        let now = time.timeSource.continuousNow
        let context = CommitContext(attention: .none, now: now, receivedAt: now)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for served in events {
                let event = served.event
                let reference = try txn.intern(event.eventId, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                let stateKey: String? =
                    switch event.category {
                    case .message: nil
                    case .state(let key): key.rawValue
                    }
                try txn.execute(
                    ServedEventInsert.ifAbsent,
                    Parameters(
                        reference.nid, roomNid, sender, event.type.rawValue, stateKey, event.originServerTimestamp.milliseconds,
                        served.raw.bytes, Int64(served.raw.bytes.count), commit),
                    effect: .changes([.timeline: [.room(room), .event(room, event.eventId)]]))
            }
            _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                stored: events.map(\.event.eventId), room: room, rules: rules, in: &txn)
        }
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The audit of `room`.
    func audit(_ room: RoomId) async throws -> ProjectionAuditReport {
        try await ProjectionAudit(registry: registry, readers: readers).audit([.room(room)])
    }
}

/// A served event with its exact bytes.
private struct StoredServedEvent: Sendable {
    /// The decoded envelope.
    let event: TimelineEvent
    /// The bytes as served.
    let raw: RawJSON
}

/// Inserts one served event the way DC's writers store it: the served bytes, unless the event is stored.
private enum ServedEventInsert: StoreStatement {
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
