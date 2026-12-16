internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import os

/// The history bundle an accepted invite unlocks (EI 1.30; spec "Receiving a key bundle event"): when this account's
/// membership in a room moves from an invite into `joined`, EI's `HistoryBundles` hears who sent the invite and when the
/// join happened by the homeserver's clock, so a bundle that inviter shared within 24 hours becomes importable and
/// `e2ee.importBundle` imports it. Without this report no bundle that arrived before its join was ever imported.
///
/// The two transitions into `joined` that carry a server time call it, as they call `AcceptedDirectInvites`: the join
/// intent's recording (Fabric accepted the invite), dated by the server's `Date` of the join's answer, and the sync
/// applier (a join the stream delivered first, or one another client of the user made), dated by the `Date` of the
/// response that carried it. The inviter is read before the transition deletes the invite row, and only a transition
/// that happened reports, so whichever path applies the join reports it once. A join with no usable `Date`, and one
/// `sync.verifyOwnMembership` settles from a read-back, report nothing, and the bundle waits for a later invite and
/// join, as the spec's rule does for a join it cannot place in time.
///
/// ```swift
/// let invite = try InviteJoins.pendingInvite(of: room, in: txn)
/// let decision = try ingest.applyOwnMembership(.joined, room: room, in: &txn)
/// try InviteJoins.report(invite, room: room, after: decision, at: answer.answeredAt, in: &txn)
/// ```
enum InviteJoins {
    /// The invite of `room` this account holds now, with its inviter; read before a join deletes the row.
    static func pendingInvite(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PendingInvite {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            meta.ownMembership == .invited, let invite = try txn.query(SummaryInputSQL.invite, nid).first, invite.kind == .invite,
            let inviterNid = invite.inviter, case .interned(let inviter) = try txn.identifier(of: inviterNid)
        else {
            return .none
        }
        return .invitedBy(inviter)
    }

    /// Reports the join to EI's history bundles when `decision` moved the account from `pending`'s invite into `joined`;
    /// any other decision (the other path already applied the join, or no invite was pending) reports nothing.
    static func report(
        _ pending: PendingInvite, room: RoomId, after decision: OwnMembershipDecision, at time: Knowledge<ServerInstant>, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .invitedBy(let inviter) = pending, case .transition(let transition) = decision, transition.entersJoined else {
            return
        }
        guard case .known(let joinedAt) = time else {
            Log.sync.notice("an accepted invite's join has no server time; a history bundle of its inviter waits")
            return
        }
        if try HistoryBundles.joined(room, invitedBy: inviter, at: joinedAt, in: &txn) {
            Log.sync.info("an accepted invite's history bundle can be imported")
        }
    }
}

/// The invite a join accepts, if any (EI 1.30).
enum PendingInvite: Sendable, Equatable {
    /// The account holds no invite for the room.
    case none
    /// An invite this user sent.
    case invitedBy(UserId)
}
