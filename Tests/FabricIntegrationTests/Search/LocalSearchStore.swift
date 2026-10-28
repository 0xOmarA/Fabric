import CryptoKit
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import Foundation

/// An account store of DC's modules with `RelationsIndex` and `SearchIndex` registered, into which a test stores
/// events exactly as tuwunel served them (the bytes of `/messages`), so the local index holds part of a room's
/// real history.
struct LocalSearchStore {
    /// The homeserver clock reading of these tests: far enough ahead that no real event is clamped.
    static let receiveLimit = ServerInstant(milliseconds: 4_000_000_000_000)

    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool

    /// A fresh store for `owner`.
    static func make(owner: UserId) async throws -> LocalSearchStore {
        let location = StoreLocation(
            root: FabricPaths(root: try TestScratch.newFolder(named: "search-local")), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
        let keys = LocalSearchKeys()
        let projections: [any Projection] = [
            RelationsIndex(ownUser: owner, plaintext: NoDecryptedPayloads()),
            SearchIndex(ownUser: owner, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(receiveLimit)),
        ]
        let registry = try ProjectionRegistry(projections)
        ScenarioAudit.register(store: location, sealing: keys, projections: projections)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        return LocalSearchStore(
            writer: try FencedWriter(store: location, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed()),
            readers: try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys))
    }

    /// Stores `events` of `room` (timeline-entered, `timeline` marked at each), records the room as unencrypted
    /// and puts a gap on top of its stored history, as a room whose older pages were never fetched has.
    func store(_ events: [TimelineEvent], raw: [RawJSON], in room: RoomId) async throws {
        let now = ContinuousClock.now
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for (event, bytes) in zip(events, raw) {
                let reference = try txn.intern(event.eventId, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                try txn.execute(
                    LocalEventInsert.ifAbsent,
                    Parameters(
                        reference.nid, roomNid, sender, event.type.rawValue, event.originServerTimestamp.milliseconds, bytes.bytes,
                        Int64(bytes.bytes.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, event.eventId)]]))
            }
            try txn.execute(LocalRoomSetup.unencrypted, roomNid, effect: .changes([.roomState: [.room(room)]]))
            try txn.execute(LocalRoomSetup.mainSequence, roomNid, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(LocalRoomSetup.gap, roomNid, effect: .changes([.timeline: [.room(room)]]))
            try txn.execute(LocalRoomSetup.gapItem, roomNid, effect: .changes([.timeline: [.room(room)]]))
        }
    }

    /// Stores `events` of `room` that a server search returned, timeline-entered as the islands of the account runtime
    /// hold them, without touching the room's setup.
    func storeServerResults(_ events: [TimelineEvent], raw: [RawJSON], in room: RoomId) async throws {
        let now = ContinuousClock.now
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for (event, bytes) in zip(events, raw) {
                let reference = try txn.intern(event.eventId, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                try txn.execute(
                    LocalEventInsert.ifAbsent,
                    Parameters(
                        reference.nid, roomNid, sender, event.type.rawValue, event.originServerTimestamp.milliseconds, bytes.bytes,
                        Int64(bytes.bytes.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, event.eventId)]]))
            }
        }
    }

    /// Releases the writer.
    func close() async {
        await writer.release()
    }
}

/// One fixed sealing key.
final class LocalSearchKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// SHA-256 of a constant.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric search integration".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        key.map(SealingKeyRead.available) ?? .unavailable(.locked)
    }
}

/// Inserts one event the way DC's timeline writers store it.
enum LocalEventInsert: StoreStatement {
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

/// The room rows a stored partial history implies.
enum LocalRoomSetup: StoreStatement {
    /// The room's confirmed unencrypted state.
    case unencrypted
    /// The main sequence.
    case mainSequence
    /// The gap above the stored history.
    case gap
    /// The gap as the main sequence's first item.
    case gapItem

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .unencrypted:
            """
            INSERT INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade,
              rotation_period_ms, rotation_period_msgs)
            VALUES (?, 1, 1, 1, NULL, NULL, 1, NULL, NULL)
            """
        case .mainSequence:
            "INSERT INTO timeline_sequence (sequence_id, room_nid, role, membership_epoch, created_commit) VALUES (?1, ?1, 1, 1, 1)"
        case .gap:
            """
            INSERT INTO timeline_gap (gap_id, sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure, created_commit)
            VALUES (?1, ?1, 'token', NULL, 7, 1, 0, NULL, 1)
            """
        case .gapItem:
            "INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit) VALUES (?1, x'00', 2, NULL, ?1, NULL, 1)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
