package import FabricCore
package import FabricStore
package import FabricSync

/// The third-party invitations of a room that are still pending (DESIGN 3.13's Invited group; spec
/// `third_party_invites.md`, `m.room.third_party_invite`): each `m.room.third_party_invite` of the room's current state
/// whose content names the invitee (`display_name`) and whose token (the state key) no member event of the room has
/// carried as `third_party_invite.signed.token`, in its content or its `unsigned.prev_content` (DC 9.9's accepted
/// tokens, which the store keeps from every path that ingests member events). A revoked invitation (content emptied)
/// and an accepted or declined one are not listed.
///
/// The display name is the text the inviter's client gave; it never holds the third-party identifier itself, so the
/// list shows it as the invitee's name.
///
/// ```swift
/// let invited = try PendingThirdPartyInvites.read(of: room, in: snapshot)
/// for entry in invited.entries { showInvited(entry.displayName, by: entry.inviter) }
/// ```
nonisolated package struct PendingThirdPartyInvites: Sendable, Equatable {
    /// The pending invitations, in token order.
    package let entries: [PendingThirdPartyInvite]

    /// The pending invitations among `invites`.
    package init(_ invites: RoomThirdPartyInvites) {
        entries = invites.pending.compactMap { invitation in
            guard case .invitation(let name) = invitation.content else {
                return nil
            }
            return PendingThirdPartyInvite(token: invitation.token, displayName: UserText(name), inviter: invitation.sender)
        }
    }

    /// The invitations `entries`, already pending.
    package init(entries: [PendingThirdPartyInvite]) {
        self.entries = entries
    }

    /// Reads `room`'s pending invitations in one snapshot.
    package static func read(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PendingThirdPartyInvites {
        PendingThirdPartyInvites(try RoomThirdPartyInvites.read(of: room, in: snapshot))
    }
}

/// One pending third-party invitation.
nonisolated package struct PendingThirdPartyInvite: Sendable, Equatable, Identifiable {
    /// The invitation's token, its state key.
    package let token: String
    /// The name the inviter's client gave the invitee.
    package let displayName: UserText
    /// Who invited.
    package let inviter: UserId

    /// An entry from its parts.
    package init(token: String, displayName: UserText, inviter: UserId) {
        self.token = token
        self.displayName = displayName
        self.inviter = inviter
    }

    /// The token identifies the invitation.
    package var id: String {
        token
    }
}
