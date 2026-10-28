internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The server-notices rule as search applies it (DC 14.2, 14.5; CR-W6-15): a document the index recorded as an
/// `m.server_notice` message is listed only in a room whose stored `m.tag` carries `m.server_notice`
/// (`ServerNoticeRule`, the one definition every surface reads).
///
/// The index keeps such a message's text and its kind; the room's tags are read when a query meets one, so tagging or
/// untagging the room changes the results with no re-indexing. Each room's status is read once per page and kept
/// here.
///
/// ```swift
/// var notices = NoticeVisibility()
/// if try notices.hides(document.kind, in: document.room, store: snapshot) { continue }
/// ```
struct NoticeVisibility {
    /// The standing of each room met so far.
    private var rooms: [RoomNid: NoticeRoomStanding] = [:]

    /// No room read yet.
    init() {}

    /// Whether a document of `kind` in `room` is hidden: a server notice in a room that ignores them.
    mutating func hides<Store: SearchReading & ~Copyable>(_ kind: SearchDocumentKind, in room: RoomNid, store: borrowing Store)
        throws(StoreFailure) -> Bool
    {
        switch kind {
        case .message:
            return false
        case .serverNotice:
            if let known = rooms[room] {
                return known == .otherRoom
            }
            let bytes = try store.query(RoomTagDocumentQuery.ofRoom, room).first
            let content = bytes.flatMap { try? TagContent(json: JSONDocument.parse($0).root) }
            let standing: NoticeRoomStanding = ServerNoticeRule.marksNoticeRoom(content) ? .noticesRoom : .otherRoom
            rooms[room] = standing
            return standing == .otherRoom
        }
    }
}

/// Whether a room is the server-notices room, where a notice is listed, or another room, where it is hidden.
private enum NoticeRoomStanding {
    /// The room carries the `m.server_notice` tag.
    case noticesRoom
    /// Any other room.
    case otherRoom
}

/// A room's stored `m.tag` content (room account data); FabricSearch's own read of the `sync` table (DC 1.3).
enum RoomTagDocumentQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The exact content bytes.
    typealias Row = [UInt8]

    /// The SQL; the primary key of `account_data` leads with scope, room and type.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 2 AND room_nid = ? AND type = 'm.tag'" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per room of a page whose hits hold a server notice.
    var heat: StatementHeat { .hot }
}
