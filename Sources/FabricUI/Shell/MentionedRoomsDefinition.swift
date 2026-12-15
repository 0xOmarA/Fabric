package import FabricCore
internal import FabricNotify
package import FabricPresentation
package import FabricStore
internal import FabricSync

/// The rail's Mentions tab count (DESIGN.md 3.5.3): the account's listed rooms whose room total counts a highlight, rooms
/// with their alerts hidden left out. Its own live query, which the spaces region starts once its first frame is drawn,
/// so nothing of it runs before the window's first frame; until it answers, the tab shows no count.
nonisolated package struct MentionedRoomsDefinition: LiveQueryDefinition {
    /// The account whose push rules decide which rooms have their alerts hidden; nil reads every room's alerts as shown.
    private let account: UserId?
    private let pushRules = StoredPushRules()

    /// The definition for `account`.
    package init(account: UserId? = nil) {
        self.account = account
    }

    /// The unread counts, the list's rooms and the push rules.
    package var interest: Set<InputKind> {
        [.unreadCounts, .roomListOrder, .pushRules]
    }

    /// Any change of those concerns the count.
    package func touches(_ changes: DirtySet, parameters: MentionedRoomsParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The rooms with a highlight, less those whose alerts are hidden: one query and, when any room has a highlight, one
    /// read of the push rules.
    package func read(_ parameters: MentionedRoomsParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int {
        let mentioned = Set(try snapshot.query(MentionedRoomsQuery.listed, NoBindings()).map(\.room))
        guard let account, !mentioned.isEmpty else {
            return mentioned.count
        }
        let hidden = try NotificationRulesReading.roomsWithAlertsHidden(Array(mentioned), account: account, in: snapshot, decoder: pushRules)
        return mentioned.subtracting(hidden).count
    }

    /// The count as read.
    package func build(_ page: Int, parameters: MentionedRoomsParameters, prior: Prior<Int>) -> Int {
        page
    }
}

/// The count's parameters: none.
nonisolated package struct MentionedRoomsParameters: Sendable, Equatable {
    /// The parameters.
    package init() {}
}

/// The listed rooms of the account whose room total counts a highlight (3.5.3, the Mentions tab's count).
nonisolated enum MentionedRoomsQuery: StoreQuery {
    /// Every such room.
    case listed

    /// None.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = MentionedRoomRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id
        FROM room_unread AS u
        JOIN room_list_entry AS e ON e.room_nid = u.room_nid
        JOIN room_ref AS r ON r.room_nid = u.room_nid
        WHERE u.thread = 1 AND u.root_nid = -1 AND u.highlight > 0
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// The rail reads it at frames that concern it.
    var heat: StatementHeat { .hot }
}

/// One room of `MentionedRoomsQuery`.
nonisolated struct MentionedRoomRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomId

    /// Decodes the row; a room ID that no longer validates is a corrupt row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            room = try RoomId(try row.text(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}
