package import FabricCore
internal import FabricJSON
package import FabricStore

/// The accepted third-party invitation tokens of DC 9.9 (spec `third_party_invites.md`): an `m.room.third_party_invite`
/// is bound when a member event carries its token as `third_party_invite.signed.token`, so the store records every
/// such token it sees, per room, and a third-party invitation is pending only while its state key is not among them.
///
/// Every path that ingests a member event records its tokens in the same transaction: the state writer for state
/// (sync state blocks, state parts, `/members`, `/state` snapshots and fetched member keys) and the timeline's event
/// store for events (the sync timeline, scrollback, `/context`, fetches by ID and the member events of a page). Both
/// read the event's content and its `unsigned.prev_content`, so a join or a leave seen only as the previous content of
/// a later member event still counts. A token is never removed while the room is kept; the forgotten room's deletion
/// drops the room's set (`ForgottenRooms`).
///
/// ```swift
/// try AcceptedInviteTokens.record(memberEvent: raw.bytes, room: nid, roomId: room, in: &txn)
/// let invites = try RoomThirdPartyInvites.read(of: room, in: snapshot)
/// ```
enum AcceptedInviteTokens {
    /// The bytes every event naming a third-party invitation contains; an event without them is not parsed.
    private static let marker = Array("third_party_invite".utf8)

    /// Records the tokens `raw` (a member event's received bytes) names in its content and its `unsigned.prev_content`.
    static func record(memberEvent raw: [UInt8], room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        for token in tokens(in: raw) {
            try txn.execute(AcceptedTokenInsert.token, Parameters(room, token), effect: .changes([.roomState: [.room(roomId)]]))
        }
    }

    /// The tokens a member event's bytes name: `content.third_party_invite.signed.token` and the same under
    /// `unsigned.prev_content`, each when it is a string.
    static func tokens(in raw: [UInt8]) -> [String] {
        guard raw.firstRange(of: marker) != nil, let root = try? JSONDocument.parse(raw).root else {
            return []
        }
        let found = [root["content"], root["unsigned"]?["prev_content"]].compactMap { content in
            content?["third_party_invite"]?["signed"]?["token"].flatMap { try? $0.string() }
        }
        return Array(Set(found)).sorted()
    }
}

/// A room's third-party invitations beside its accepted tokens, read in one snapshot (DC 9.9): what the member list's
/// Invited group needs to list the invitations still pending.
package struct RoomThirdPartyInvites: Sendable, Equatable {
    /// Every valid `m.room.third_party_invite` of the room's current state, in state-key order.
    package let invitations: [ThirdPartyInvitation]
    /// Every token a member event of the room carried.
    package let acceptedTokens: Set<String>

    /// The invitations and tokens from their parts.
    package init(invitations: [ThirdPartyInvitation], acceptedTokens: Set<String>) {
        self.invitations = invitations
        self.acceptedTokens = acceptedTokens
    }

    /// The invitations still pending, in state-key order: named (not revoked) and bound by no member event, whether the
    /// member event accepted the invitation (a join) or declined it (a leave) (spec `third_party_invites.md`).
    package var pending: [ThirdPartyInvitation] {
        invitations.filter { invitation in
            guard case .invitation = invitation.content else {
                return false
            }
            return !acceptedTokens.contains(invitation.token)
        }
    }

    /// Reads `room`'s third-party invitations and accepted tokens; a room the store never interned has neither.
    package static func read<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> RoomThirdPartyInvites
    {
        guard case .interned(let nid) = try store.lookup(room) else {
            return RoomThirdPartyInvites(invitations: [], acceptedTokens: [])
        }
        let invitations = try store.query(ThirdPartyInviteStateQuery.ofRoom, nid).compactMap(\.invitation)
        let tokens = try store.query(AcceptedTokenQuery.ofRoom, nid)
        return RoomThirdPartyInvites(invitations: invitations, acceptedTokens: Set(tokens))
    }
}

/// One `m.room.third_party_invite` of a room's current state.
package struct ThirdPartyInvitation: Sendable, Equatable {
    /// The state key, which is the invitation's token.
    package let token: String
    /// Who sent the invitation (or its revocation).
    package let sender: UserId
    /// What the content says.
    package let content: ThirdPartyInvitationContent

    /// An invitation from its parts.
    package init(token: String, sender: UserId, content: ThirdPartyInvitationContent) {
        self.token = token
        self.sender = sender
        self.content = content
    }
}

/// What an `m.room.third_party_invite`'s content says.
package enum ThirdPartyInvitationContent: Sendable, Equatable {
    /// An invitation of the person the inviter's client named `displayName` (never the third-party identifier itself).
    case invitation(displayName: String)
    /// Revoked: the content was emptied, or carries no display name.
    case revoked
}

/// One stored `m.room.third_party_invite` row.
private struct ThirdPartyInviteRow: SQLRowDecodable {
    /// The invitation, or `nil` for a row whose sender or bytes are unreadable or whose content is invalid.
    let invitation: ThirdPartyInvitation?

    /// Decodes `state_key, validity, raw, sender user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let token = try row.text(0)
        let valid = try row.code(FabricStore.StateContentValidity.self, 1) == .valid
        let raw = try row.blob(2)
        guard let sender = try? UserId(try row.text(3)) else {
            invitation = nil
            return
        }
        guard valid, let root = try? JSONDocument.parse(raw).root, let content = root["content"] else {
            invitation = ThirdPartyInvitation(token: token, sender: sender, content: .revoked)
            return
        }
        switch content["display_name"].flatMap({ try? $0.string() }) {
        case .some(let name) where !name.isEmpty: invitation = ThirdPartyInvitation(token: token, sender: sender, content: .invitation(displayName: name))
        case .some, .none: invitation = ThirdPartyInvitation(token: token, sender: sender, content: .revoked)
        }
    }
}

/// A room's `m.room.third_party_invite` keys with their events, through the `room_state` primary key prefix.
private enum ThirdPartyInviteStateQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One invitation.
    typealias Row = ThirdPartyInviteRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.state_key, s.validity, e.raw, u.user_id FROM room_state AS s
        JOIN event AS e ON e.event_nid = s.event_nid JOIN user_ref AS u ON u.user_nid = e.sender_nid
        WHERE s.room_nid = ?1 AND s.type = 'm.room.third_party_invite' ORDER BY s.state_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's accepted tokens.
private enum AcceptedTokenQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// A token.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT token FROM accepted_invite_token WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records one accepted token.
private enum AcceptedTokenInsert: StoreStatement {
    /// The insert, kept when the token is already recorded.
    case token

    /// The room and the token.
    typealias Bindings = Parameters<RoomNid, String>

    /// The SQL.
    var sql: StaticString { "INSERT INTO accepted_invite_token (room_nid, token) VALUES (?1, ?2) ON CONFLICT (room_nid, token) DO NOTHING" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
