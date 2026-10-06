import FabricCore
import FabricE2EE
import FabricStore
import FabricSync

/// Reads of the room list, summaries, key requests and re-decryption work the key-delivery tests assert on.
extension EngineProbes {
    /// The listed rooms in room-list order.
    static func listOrder(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        try snapshot.query(ListOrderProbe.all, NoBindings())
    }

    /// The room's preview state code (`PreviewState`).
    static func previewState(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewState? {
        try snapshot.query(PreviewStateProbe.ofRoom, room.rawValue).first.flatMap(PreviewState.init(rawValue:))
    }

    /// The event the room's summary points at as its latest event.
    static func latestEvent(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        try snapshot.query(LatestEventProbe.ofRoom, room.rawValue).first
    }

    /// The room's total highlight count.
    static func highlight(of room: RoomId, account: UserId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UnreadCount? {
        guard case .counted(let counts) = try UnreadRead.counts(of: room, account: account, in: snapshot) else {
            return nil
        }
        return counts.total.highlight
    }

    /// The room's total notify count.
    static func notify(of room: RoomId, account: UserId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UnreadCount? {
        guard case .counted(let counts) = try UnreadRead.counts(of: room, account: account, in: snapshot) else {
            return nil
        }
        return counts.total.notify
    }

    /// The state codes of every key request row (`RequestState`: 1 pending, 2 sent, 3 fulfilled, 4 cancelled).
    static func keyRequestStates(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [Int64] {
        try snapshot.query(KeyRequestProbe.states, NoBindings())
    }

    /// The sessions waiting for the re-decryption job.
    static func redecryptMarks(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try snapshot.query(RedecryptMarkProbe.count, NoBindings()).first ?? 0
    }

    /// The events among `events` that EI stored as decrypted.
    static func decrypted(_ events: [EventId], _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [EventId] {
        var decrypted: [EventId] = []
        for event in events where try decryptedBody(event, snapshot) != nil {
            decrypted.append(event)
        }
        return decrypted
    }

    /// Whether `device` of `user` is stored and `user`'s self-signing key is stored as valid.
    static func crossSignedDeviceKnown(_ device: DeviceId, of user: UserId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        let devices = try snapshot.query(DeviceProbe.ofUser, user.rawValue)
        let selfSigning = try snapshot.query(SelfSigningProbe.validOfUser, user.rawValue).first ?? 0
        return devices.contains(device.rawValue) && selfSigning > 0
    }
}

/// The listed rooms by sort key.
private enum ListOrderProbe: StoreQuery {
    /// Every entry.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM room_list_entry AS e JOIN room_ref AS r ON r.room_nid = e.room_nid ORDER BY e.sort_key"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's preview state.
private enum PreviewStateProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT s.preview_state FROM room_summary AS s JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's latest event.
private enum LatestEventProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id FROM room_summary AS s JOIN room_ref AS r ON r.room_nid = s.room_nid
        JOIN event_ref AS er ON er.event_nid = s.latest_event_nid WHERE r.room_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The key request rows.
private enum KeyRequestProbe: StoreQuery {
    /// Every row's state.
    case states

    /// No parameters.
    typealias Bindings = NoBindings
    /// A state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM key_request ORDER BY session_id" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The re-decryption marks.
private enum RedecryptMarkProbe: StoreQuery {
    /// Their number.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM redecrypt_mark" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A user's stored devices.
private enum DeviceProbe: StoreQuery {
    /// By user ID.
    case ofUser

    /// The user ID.
    typealias Bindings = String
    /// A device ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT d.device_id FROM device AS d JOIN user_ref AS u ON u.user_nid = d.user_nid WHERE u.user_id = ?1 AND d.listing = 1"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A user's valid self-signing key.
private enum SelfSigningProbe: StoreQuery {
    /// By user ID.
    case validOfUser

    /// The user ID.
    typealias Bindings = String
    /// The number of such keys.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT COUNT(*) FROM cross_signing_key AS k JOIN user_ref AS u ON u.user_nid = k.user_nid
        WHERE u.user_id = ?1 AND k.usage = 2 AND k.validity = 1
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
