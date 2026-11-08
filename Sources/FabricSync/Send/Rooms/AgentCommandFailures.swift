package import FabricCore
package import FabricStore
internal import FabricWork

/// The definitive failure of an agent's room command (agent access 6.3, 15.10, 15.11, 15.14; C54). A failed intent of a
/// serial lane waits for the user's Retry or Cancel, and every later send and membership change of its room waits
/// behind it. The interface removes its own refused membership changes once the window said why (`FailedIntentDismissal`),
/// since nothing in the timeline offers Retry or Cancel for one. An agent's command has no window either: its client
/// reads the failure from its operation, which the store keeps once the intent row is gone (`AgentCommands`). So the
/// kinds that put an agent's command on a room's lane with no outgoing row (`sync.membership`, `sync.setState`) take
/// its failure themselves (`FailureHandling.handledByOwner`): the intent goes in the failing transaction, the operation
/// reads `failed` with the server's reason, and the room's lane moves on. The user's own commands keep C54's rule.
///
/// An agent's refused answer to an invitation also dismisses the invitation locally (DC 9.2, agent access 15.11): a
/// decline answered `M_NOT_FOUND` or `M_UNKNOWN` (the server forgot the room), or an acceptance answered `M_FORBIDDEN`
/// (the invitation was withdrawn, or the inviting server forgot it), while the store still holds the invitation. The
/// dismissal is keyed by the invitation's digest, so a new invitation to the room shows again.
///
/// ```swift
/// func failing(_ payload: MembershipCommand, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure) -> FailureHandling {
///     try AgentCommandFailures.handling(of: payload, because: reason, in: &txn)
/// }
/// ```
enum AgentCommandFailures {
    /// `.handledByOwner` when the intent whose failure `txn` writes is an agent's command, `.awaitsUser` otherwise.
    static func handling(in txn: borrowing WriteTransaction) throws(StoreFailure) -> FailureHandling {
        guard case .command(let origin) = try FirstMessageSends.source(of: txn), case .agentAccess = origin else {
            return .awaitsUser
        }
        return .handledByOwner(discarding: [])
    }

    /// `handling(in:)` for a membership change, dismissing an invitation the agent's refused answer leaves stale.
    static func handling(of payload: MembershipCommand, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        let handling = try handling(in: txn)
        guard case .handledByOwner = handling, case .rejected(let code) = reason else {
            return handling
        }
        switch (payload.action, code.rawValue) {
        case (.leave, "M_NOT_FOUND"), (.leave, "M_UNKNOWN"), (.join, "M_FORBIDDEN"):
            try InviteDismissals.dismiss(payload.room, reason: .serverForgotRoom, in: &txn)
        case (.leave, _), (.join, _), (.invite, _), (.kick, _), (.ban, _), (.unban, _), (.knock, _), (.forget, _):
            break
        }
        return handling
    }
}

/// Local dismissals of invitations (DC 9.2 `invite_dismissal`): the room list hides an invitation whose digest a
/// dismissal names, until a different invitation arrives (`StaleDismissalDelete`).
package enum InviteDismissals {
    /// Dismisses the invitation the store holds for `room`, for `reason`; whether there was one to dismiss.
    @discardableResult
    package static func dismiss(_ room: RoomId, reason: DismissReason, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), let digest = try txn.query(InviteDigestQuery.byRoom, Parameters(nid)).first else {
            return false
        }
        try txn.execute(InviteDismissalUpsert.upsert, Parameters(nid, digest, reason), effect: .changes([.membership: [.room(room)]]))
        return true
    }

    /// Whether the store holds an invitation to `room` that the user dismissed.
    package static func isDismissed(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room), let row = try snapshot.query(ListInviteQuery.ofRoom, nid).first else {
            return false
        }
        return row.dismissal == .dismissed
    }
}

/// The digest of a room's stored invitation.
enum InviteDigestQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The digest.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT digest FROM room_invite WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per refused answer to an invitation.
    var heat: StatementHeat { .ordinary }
}

/// Records a local dismissal of a room's invitation, replacing an earlier one.
enum InviteDismissalUpsert: StoreStatement {
    /// Insert or replace.
    case upsert

    /// The room, the invitation's digest and the reason.
    typealias Bindings = Parameters<RoomNid, [UInt8], DismissReason>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO invite_dismissal (room_nid, digest, reason) VALUES (?, ?, ?)
        ON CONFLICT(room_nid) DO UPDATE SET digest = excluded.digest, reason = excluded.reason
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per dismissal.
    var heat: StatementHeat { .ordinary }
}
