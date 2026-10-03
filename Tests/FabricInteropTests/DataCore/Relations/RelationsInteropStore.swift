import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestDoubles
import Foundation

/// An account store with `RelationsIndex` registered that ingests events exactly as tuwunel served them.
///
/// It stands in for DC's sync ingest, which a later package owns: each served event is decoded with its
/// room as the container, stored through `RedactionCascade.arrival` with `timeline` marked at the event,
/// and a served redaction is applied through `RedactionCascade.apply`, so the relations index sees the
/// same inputs as in production.
struct RelationsInteropStore {
    /// The writer, with the relations index registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The registry, for the audit.
    let registry: ProjectionRegistry

    /// A fresh store whose own user is `ownUser`.
    static func make(ownUser: UserId) async throws -> RelationsInteropStore {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-relations-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        return RelationsInteropStore(writer: writer, readers: readers, registry: registry)
    }

    /// Stores served events of `room`, in order, in one commit numbered `commit`.
    func ingest(_ served: [JSONView], room: RoomId, rules: RoomVersionRules, commit: Int64) async throws {
        let events = try served.map { view in StoredServedEvent(event: try TimelineEvent(json: view, room: .container(room)), raw: view.raw) }
        let context = CommitContext(attention: .none, now: ContinuousClock.now, receivedAt: ContinuousClock.now)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            let cascade = RedactionCascade(eraser: NoStoredPayloads())
            let roomNid = try txn.intern(room)
            var redactionsInBatch: [EventId: EventNid] = [:]
            for served in events {
                let event = served.event
                let form = try cascade.arrival(of: event.eventId, raw: served.raw, room: room, rules: rules, redactionsInBatch: redactionsInBatch, in: txn)
                let reference = try txn.intern(event.eventId, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                let stateKey: String? =
                    switch event.category {
                    case .message: nil
                    case .state(let key): key.rawValue
                    }
                let columns: ServedColumns
                switch form {
                case .alreadyStored: continue
                case .asReceived: columns = ServedColumns(bytes: served.raw.bytes, redaction: 1, redactedBy: nil)
                case .redacted(let redacted): columns = ServedColumns(bytes: redacted.bytes, redaction: 2, redactedBy: redacted.redaction.value)
                }
                try txn.execute(
                    ServedEventInsert.event,
                    Parameters(
                        reference.nid, roomNid, sender, event.type.rawValue, stateKey, event.originServerTimestamp.milliseconds,
                        columns.redaction, columns.redactedBy, columns.bytes, Int64(columns.bytes.count), commit),
                    effect: .changes([.timeline: [.room(room), .event(room, event.eventId)]]))
                if case .target(let target) = event.redactionTarget(under: rules) {
                    redactionsInBatch[target] = reference.nid
                    _ = try cascade.apply(redaction: reference.nid, target: target, room: room, rules: rules, in: &txn)
                }
            }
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

/// The bytes and redaction columns a served event is stored with.
private struct ServedColumns {
    /// The stored bytes.
    let bytes: [UInt8]
    /// `event.redaction`.
    let redaction: Int64
    /// `event.redacted_by`.
    let redactedBy: Int64?
}

/// Inserts one served event the way DC's ingest stores it.
private enum ServedEventInsert: StoreStatement {
    /// The insert.
    case event

    /// event, room, sender, type, state key, timestamp, redaction, redacted by, bytes, size, first commit.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, String?, Int64, Int64, Int64?, [UInt8], Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit)
        VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, 1, ?)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
