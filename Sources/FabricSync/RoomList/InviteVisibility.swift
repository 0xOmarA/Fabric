internal import FabricCore
package import FabricStore

/// Whether an invite shows, the one predicate of DC 9.2 that the room list and PN's ledger both read: invites from
/// users in `ignored_user`, and every invite while `m.invite_permission_config` blocks invitations, are hidden from the
/// list and never notify.
///
/// A blocking setting covers invites the server still delivers and invites the store already holds: the
/// specification asks the server to stop serving them, but an older server, or one that delivered the invite before
/// the setting reached it, may not. Lifting the block shows the stored invites again.
///
/// ```swift
/// switch try InviteVisibility.of(inviter: invite.inviter, in: txn) {
/// case .shown: notify()
/// case .hidden(let reason): suppress(reason)
/// }
/// ```
package enum InviteVisibility: Sendable, Equatable {
    /// The invite shows in the list and may notify.
    case shown
    /// The invite is hidden, for this reason.
    case hidden(InviteHiding)

    /// The visibility of an invite from `inviter` (absent when the stripped state names none) in `store`.
    package static func of<Store: RoomStateQuerying & ~Copyable>(inviter: UserNid?, in store: borrowing Store) throws(StoreFailure) -> InviteVisibility {
        if let inviter, try !store.query(IgnoredUserQuery.byUser, inviter).isEmpty {
            return .hidden(.ignoredInviter)
        }
        if try InvitePermissionSetting.read(in: store) == .blockAll {
            return .hidden(.invitesBlocked)
        }
        return .shown
    }
}

/// Why an invite is hidden (DC 9.2).
package enum InviteHiding: Sendable, Equatable {
    /// The user ignores the inviter.
    case ignoredInviter
    /// The user's `m.invite_permission_config` blocks every invitation (`default_action: block`).
    case invitesBlocked
}
