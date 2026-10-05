import FabricCore
import FabricStore
import Foundation

/// Writes synthetic events into the `sync` module's `event` table through the real interning path.
enum EventSeeder {
    /// Events per seeding transaction.
    static let batch = 2_000

    /// Seeds `count` events into `rooms` rooms (round robin) with deterministic raw bytes of about
    /// `rawSize` bytes, `batch` events per fenced transaction.
    static func seed(_ writer: FencedWriter, count: Int, rooms: Int, rawSize: Int = 160) async throws {
        let roomIDs = try (0..<rooms).map { try RoomId("!room\($0):seed.example") }
        let sender = try UserId("@seeder:seed.example")
        for start in stride(from: 0, to: count, by: batch) {
            let range = start..<min(start + batch, count)
            try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
                let senderNid = try txn.intern(sender)
                for index in range {
                    let room = try txn.intern(roomIDs[index % rooms])
                    let event = try Self.eventID(index)
                    let reference = try txn.intern(event, receivedIn: room)
                    let raw = Self.raw(index, event: event, size: rawSize)
                    try txn.execute(
                        SeedEventInsert.event,
                        Parameters(reference.nid, room, senderNid, Int64(1_700_000_000_000 + index), raw, Int64(raw.count)),
                        effect: .bookkeeping)
                }
            }
        }
    }

    /// The event ID of the event at `index`.
    static func eventID(_ index: Int) throws(StoreFailure) -> EventId {
        do {
            return try EventId("$seed\(index)")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bad seed event ID"))
        }
    }

    /// Deterministic raw bytes of about `size` bytes.
    static func raw(_ index: Int, event: EventId, size: Int) -> [UInt8] {
        let head = "{\"event_id\":\"\(event.rawValue)\",\"type\":\"m.room.message\",\"content\":{\"body\":\""
        let body = String(repeating: "m\(index % 10)", count: max(1, (size - head.count - 4) / 2))
        return Array((head + body + "\"}}").utf8)
    }
}

/// Inserts one seeded event.
enum SeedEventInsert: StoreStatement {
    /// The insert.
    case event

    /// Event, room, sender, timestamp, raw bytes and their size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, Int64, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction,
                           redacted_by, raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, 'm.room.message', NULL, ?4, 1, 1, NULL, ?5, ?6, 1, 1, 2)
        """
    }

    /// The sync module.
    var module: SchemaModuleID { SyncModule.id }
}
