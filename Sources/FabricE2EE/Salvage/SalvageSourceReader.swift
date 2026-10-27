internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// Reads a retired store for `e2ee.salvageRetired` (EI 1.11) through its own readers and key: the next inbound Megolm
/// sessions after the cursor, unsealed with the source's key and resolved to room and user IDs through the source's own
/// interning, and its verified pins of other users. It reads only columns the `e2ee` module has had since its first
/// version, so a store retired under an earlier build, which nothing migrates, reads the same way.
enum SalvageSourceReader {
    /// Up to `limit` sessions after `cursor` in `snapshot`, oldest first, with the last `session_nid` read.
    static func sessions(after cursor: Int64, limit: Int, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SalvagePage {
        var sessions: [SalvagedSession] = []
        var last = cursor
        let rows = try snapshot.query(SalvagePageQuery.next, Parameters(cursor, Int64(limit)))
        for row in rows {
            last = row.nid
            guard let id = CryptoSessionID(row.session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: snapshot) else {
                continue
            }
            sessions.append(
                SalvagedSession(
                    room: row.room, senderUser: row.sender, senderCurve: stored.sender.curve, claimedEd25519: stored.sender.claimedEd25519,
                    state: stored.state, sharedHistory: stored.sharedHistory))
        }
        return SalvagePage(sessions: sessions, last: last, read: rows.count)
    }

    /// The verified pins of users other than `owner` in `snapshot`.
    static func verifiedPins(except owner: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [SalvagedPin] {
        try snapshot.query(SalvagePinQuery.verified, NoBindings()).filter { $0.user != owner }
    }
}

/// One page read from a source.
struct SalvagePage: Sendable {
    /// The sessions that unsealed and resolved.
    let sessions: [SalvagedSession]
    /// The last `session_nid` read, the cursor of the next page.
    let last: Int64
    /// How many rows the page read (the limit when more may follow).
    let read: Int
}

/// One session of a source, with its room and sender as the source names them. Unloggable: it holds the ratchet.
struct SalvagedSession: Sendable, CustomReflectable {
    /// The session's room.
    let room: RoomId
    /// The owner of the creating device, as the source's delivering channel established it.
    let senderUser: UserId
    /// The creating device's identity key.
    let senderCurve: Curve25519PublicKey
    /// The Ed25519 key the creating device claimed.
    let claimedEd25519: Ed25519PublicKey
    /// The ratchet at the source's first known index.
    let state: MegolmInboundState
    /// Whether the keys may be shared with later joiners.
    let sharedHistory: SharedHistory

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// One verified pin of a source.
struct SalvagedPin: SQLRowDecodable, Sendable, Equatable {
    /// The pinned user.
    let user: UserId
    /// The master key the source verified.
    let masterKey: [UInt8]

    /// Decodes `user_id, master_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let user = try? UserId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.user = user
        masterKey = try row.blob(1)
    }
}

/// One row of a source's session page.
struct SalvagePageRow: Sendable, SQLRowDecodable {
    /// The session's internal number in the source, the cursor.
    let nid: Int64
    /// The session.
    let session: FabricCore.MegolmSessionId
    /// Its room.
    let room: RoomId
    /// The owner of its creating device.
    let sender: UserId

    /// Decodes `session_nid, session_id, room_id, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        guard let session = try? FabricCore.MegolmSessionId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        guard let room = try? RoomId(try row.text(2)) else {
            throw row.failure(2, .outOfRange)
        }
        guard let sender = try? UserId(try row.text(3)) else {
            throw row.failure(3, .outOfRange)
        }
        self.session = session
        self.room = room
        self.sender = sender
    }
}

/// One page of a source's sessions in `session_nid` order after a cursor; the primary key serves the range.
private enum SalvagePageQuery: StoreQuery {
    /// The next page.
    case next

    /// The cursor and the page size.
    typealias Bindings = Parameters<Int64, Int64>
    /// One session.
    typealias Row = SalvagePageRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.session_nid, m.session_id, r.room_id, u.user_id FROM inbound_megolm AS m
        JOIN room_ref AS r ON r.room_nid = m.room_nid JOIN user_ref AS u ON u.user_nid = m.sender_user_nid
        WHERE m.session_nid > ?1 ORDER BY m.session_nid LIMIT ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A source's verified pins.
private enum SalvagePinQuery: StoreQuery {
    /// Every one (state 2 is `PinState.verified`).
    case verified

    /// No parameters.
    typealias Bindings = NoBindings
    /// One pin.
    typealias Row = SalvagedPin

    /// The SQL.
    var sql: StaticString {
        "SELECT u.user_id, p.master_key FROM identity_pin AS p JOIN user_ref AS u ON u.user_nid = p.user_nid WHERE p.state = 2 ORDER BY p.user_nid"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
