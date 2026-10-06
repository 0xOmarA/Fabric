internal import FabricCore
internal import FabricStore

/// One page of held sessions in `session_nid` order, after a cursor (EI 1.31): the primary key serves the
/// range, so a page costs the same at the start of a store as at its end.
enum ExportPageQuery: StoreQuery {
    /// The next page.
    case next

    /// The cursor and the page size.
    typealias Bindings = Parameters<Int64, Int64>
    /// One session.
    typealias Row = ExportPageRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.session_nid, m.session_id, r.room_id FROM inbound_megolm AS m JOIN room_ref AS r ON r.room_nid = m.room_nid
        WHERE m.session_nid > ?1 ORDER BY m.session_nid LIMIT ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One row of an export page.
struct ExportPageRow: Sendable, SQLRowDecodable {
    /// The session's internal number, the cursor.
    let nid: Int64
    /// The session.
    let session: MegolmSessionId
    /// Its room.
    let room: RoomId

    /// Decodes `session_nid, session_id, room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        guard let session = try? MegolmSessionId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        guard let room = try? RoomId(try row.text(2)) else {
            throw row.failure(2, .outOfRange)
        }
        self.session = session
        self.room = room
    }
}
