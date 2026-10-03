import FabricCore
import FabricStore
import Foundation

/// Seeds an account store with rooms as the summary and list projections will leave them: one `room_meta`,
/// `room_summary`, room-total `room_unread` and `room_list_entry` row per room, plus `eventsPerRoom` events.
enum RoomListSeeder {
    /// Rooms per seeding transaction.
    static let batch = 250

    /// Seeds `rooms` rooms.
    static func seed(_ writer: FencedWriter, rooms: Int, eventsPerRoom: Int) async throws {
        for start in stride(from: 0, to: rooms, by: batch) {
            let range = start..<min(start + batch, rooms)
            try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
                let sender = try txn.intern(try FixtureIDs.user("@seeder:list.example"))
                for index in range {
                    let room = try txn.intern(try FixtureIDs.room(Self.roomID(index)))
                    let timestamp = Int64(1_700_000_000_000 + index * 1_000)
                    try txn.execute(RoomRowInsert.meta, RoomRowBindings(room), effect: .bookkeeping)
                    try txn.execute(
                        RoomRowInsert.summary, RoomRowBindings(room, Array("Room \(index)".utf8), timestamp), effect: .bookkeeping)
                    try txn.execute(RoomRowInsert.unread, RoomRowBindings(room, Int64(index % 7)), effect: .bookkeeping)
                    try txn.execute(
                        RoomRowInsert.listEntry, RoomRowBindings(room, sortKey(room: room, timestamp: timestamp)), effect: .bookkeeping)
                    for position in 0..<eventsPerRoom {
                        try insertEvent("$r\(index)e\(position)", room: room, sender: sender, timestamp: timestamp, &txn)
                    }
                }
            }
        }
    }

    /// One incoming message in each of `rooms`: the event, and the summary, count and list rows it moves.
    static func newMessages(in rooms: [Int], at timestamp: Int64, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let sender = try txn.intern(try FixtureIDs.user("@seeder:list.example"))
        for index in rooms {
            let room = try txn.intern(try FixtureIDs.room(roomID(index)))
            try insertEvent("$new\(index)at\(timestamp)", room: room, sender: sender, timestamp: timestamp, &txn)
            try txn.execute(RoomRowUpdate.summary, RoomRowBindings(timestamp, room), effect: .bookkeeping)
            try txn.execute(RoomRowUpdate.unread, RoomRowBindings(room), effect: .bookkeeping)
            try txn.execute(RoomRowUpdate.listEntry, RoomRowBindings(sortKey(room: room, timestamp: timestamp), room), effect: .bookkeeping)
        }
    }

    /// The room ID of room `index`.
    static func roomID(_ index: Int) -> String {
        "!list\(index):list.example"
    }

    /// The memcmp sort key of a room in the `rooms` section: section, inverted timestamp, room (DC 10.5).
    static func sortKey(room: RoomNid, timestamp: Int64) -> [UInt8] {
        [UInt8(ListSection.rooms.rawValue)] + bigEndian(UInt64(bitPattern: Int64.max - timestamp))
            + bigEndian(UInt64(bitPattern: room.value))
    }

    /// Eight big-endian bytes.
    private static func bigEndian(_ value: UInt64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /// Interns and stores one message event.
    private static func insertEvent(
        _ id: String, room: RoomNid, sender: UserNid, timestamp: Int64, _ txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let event = try FixtureIDs.event(id)
        let reference = try txn.intern(event, receivedIn: room)
        let raw = EventSeeder.raw(Int(reference.nid.value), event: event, size: 200)
        try txn.execute(
            SeedEventInsert.event, Parameters(reference.nid, room, sender, timestamp, raw, Int64(raw.count)),
            effect: .bookkeeping)
    }
}

/// Inserts the per-room rows of the projections.
enum RoomRowInsert: StoreStatement {
    /// `room_meta`.
    case meta
    /// `room_summary`.
    case summary
    /// `room_unread`.
    case unread
    /// `room_list_entry`.
    case listEntry

    /// Bound per case; every case binds the room first.
    typealias Bindings = RoomRowBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .meta:
            "INSERT INTO room_meta VALUES (?1, 1, 1, 1, 2, 1, 2, NULL, 1, 1, 1, 1, 3, 1, 0)"
        case .summary:
            """
            INSERT INTO room_summary VALUES (?1, ?2, 1, NULL, 1, 1, 2, 1, NULL, NULL, NULL, 5, 1, ?3, 1,
                                             CAST('[]' AS BLOB), NULL, NULL, 1)
            """
        case .unread:
            "INSERT INTO room_unread VALUES (?1, 1, -1, ?2, 0, 0, 0, 1)"
        case .listEntry:
            "INSERT INTO room_list_entry VALUES (?1, 3, ?2)"
        }
    }

    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// Moves the per-room rows after a new message.
enum RoomRowUpdate: StoreStatement {
    /// The summary's activity.
    case summary
    /// The room-total count.
    case unread
    /// The list position.
    case listEntry

    /// Bound per case.
    typealias Bindings = RoomRowBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .summary: "UPDATE room_summary SET bump_ts = ?1, bump_commit = bump_commit + 1 WHERE room_nid = ?2"
        case .unread: "UPDATE room_unread SET unread = unread + 1 WHERE room_nid = ?1 AND thread = 1 AND root_nid = -1"
        case .listEntry: "UPDATE room_list_entry SET sort_key = ?1 WHERE room_nid = ?2"
        }
    }

    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// Bindings of the room-row statements: any of the shapes they use.
struct RoomRowBindings: SQLBindable {
    /// The values in parameter order.
    private let values: [RoomRowValue]

    /// One room.
    init(_ room: RoomNid) {
        values = [.integer(room.value)]
    }

    /// A room and an integer.
    init(_ room: RoomNid, _ value: Int64) {
        values = [.integer(room.value), .integer(value)]
    }

    /// A room and bytes.
    init(_ room: RoomNid, _ bytes: [UInt8]) {
        values = [.integer(room.value), .blob(bytes)]
    }

    /// A room, bytes and an integer.
    init(_ room: RoomNid, _ bytes: [UInt8], _ value: Int64) {
        values = [.integer(room.value), .blob(bytes), .integer(value)]
    }

    /// An integer and a room.
    init(_ value: Int64, _ room: RoomNid) {
        values = [.integer(value), .integer(room.value)]
    }

    /// Bytes and a room.
    init(_ bytes: [UInt8], _ room: RoomNid) {
        values = [.blob(bytes), .integer(room.value)]
    }

    /// Binds the values in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        for value in values {
            switch value {
            case .integer(let integer): try cursor.bind(integer)
            case .blob(let bytes): try cursor.bind(bytes)
            }
        }
    }
}

/// One bound value.
private enum RoomRowValue: Sendable {
    /// An integer.
    case integer(Int64)
    /// Bytes.
    case blob([UInt8])
}
