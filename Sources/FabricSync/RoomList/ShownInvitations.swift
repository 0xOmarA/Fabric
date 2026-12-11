package import FabricCore
package import FabricStore

/// The invitations the Invitations section lists, read from the store as a whole and not from the page the sidebar has
/// loaded (hostile-input B17): what Decline All Invitations… counts in its question and declines. A room counts while
/// the account's own membership is `invite` and its `room_invite` row is an invitation (never a request to join, a
/// `knock`), not dismissed on this Mac, and shown by `InviteVisibility` (not from an ignored user, not while
/// `m.invite_permission_config` blocks invitations). Joined, left and banned rooms, requests to join and hidden
/// invitations are never in it.
///
/// ```swift
/// let rooms = try ShownInvitations.rooms(in: snapshot)
/// ```
package enum ShownInvitations {
    /// Whether the sidebar can show the invitation to this room.
    package static func contains(_ room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard let row = try snapshot.query(PendingInvitationByRoom.query, room).first else { return false }
        return try InviteVisibility.of(inviter: row.inviter, in: snapshot) == .shown
    }

    /// Every listed invitation's room, in room order.
    package static func rooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        var rooms: [RoomId] = []
        for row in try snapshot.query(PendingInvitationQuery.all, NoBindings()) {
            guard case .shown = try InviteVisibility.of(inviter: row.inviter, in: snapshot), case .interned(let room) = try snapshot.identifier(of: row.room)
            else {
                continue
            }
            rooms.append(room)
        }
        return rooms
    }
}

/// The pending invitation of a notification's room, using its primary key.
private enum PendingInvitationByRoom: StoreQuery {
    /// By room.
    case query

    /// The room nid.
    typealias Bindings = RoomNid
    /// The pending invitation and its inviter.
    typealias Row = PendingInvitationRow

    /// Matches the sidebar's membership and dismissal rules.
    var sql: StaticString {
        """
        SELECT i.room_nid, i.inviter_nid FROM room_invite AS i
        JOIN room_meta AS m ON m.room_nid = i.room_nid AND m.own_membership = 2
        LEFT JOIN invite_dismissal AS d ON d.room_nid = i.room_nid AND d.digest = i.digest
        WHERE i.room_nid = ?1 AND i.kind = 1 AND d.room_nid IS NULL
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The rooms whose own membership is `invite` with an invitation row this Mac has not dismissed, with their inviters.
private enum PendingInvitationQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One invitation.
    typealias Row = PendingInvitationRow

    /// The SQL: `room_meta.own_membership` 2 is `invite`, `room_invite.kind` 1 an invitation; a dismissal counts only
    /// while its digest names this invitation (DC 9.2).
    var sql: StaticString {
        """
        SELECT i.room_nid, i.inviter_nid FROM room_invite AS i
        JOIN room_meta AS m ON m.room_nid = i.room_nid AND m.own_membership = 2
        LEFT JOIN invite_dismissal AS d ON d.room_nid = i.room_nid AND d.digest = i.digest
        WHERE i.kind = 1 AND d.room_nid IS NULL
        ORDER BY i.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One pending invitation.
private struct PendingInvitationRow: Sendable, SQLRowDecodable {
    /// Its room.
    let room: RoomNid
    /// Its inviter, when the stripped state names one.
    let inviter: UserNid?

    /// Decodes `room_nid, inviter_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RoomNid(row: row)
        inviter = try SummaryColumns.optionalUser(row, 1)
    }
}
