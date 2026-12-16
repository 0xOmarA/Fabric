internal import FabricCore
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// Keeps an accepted direct invite direct (DC 9.5; spec "Direct Messaging": the invitee's client records the room in
/// `m.direct` too). An invite is direct while its `room_invite` row exists, and the own join deletes that row; the
/// inviter cannot write the invitee's `m.direct`, so without this the room would turn into an ordinary room on
/// accept and `openDM(inviter)` would create a second chat.
///
/// Both transitions into `joined` call it: the join intent's recording (Fabric accepted the invite) and the sync
/// applier (a join the stream delivered first, or one another client of the user made). Each reads the pending
/// listing before the transition deletes the invite row and queues the `m.direct` edit only when the transition
/// happened, so whichever of the two applies the join queues it once; another device doing the same adds an entry
/// the merge already holds (DC 13).
///
/// A guest may not write `m.direct` (DC 9.10): its acceptance is held locally in `direct_held` instead
/// (`DirectAcceptance.heldLocally`), in the same transaction, and directness counts the held row.
///
/// ```swift
/// let listing = try AcceptedDirectInvites.pendingListing(of: room, account: me, in: txn)
/// let decision = try ingest.applyOwnMembership(.joined, room: room, in: &txn)
/// try AcceptedDirectInvites.list(listing, after: decision, acceptance: .listedInAccountData, documents: documents, trace: trace, in: &txn)
/// ```
enum AcceptedDirectInvites {
    /// The `m.direct` entry `room` needs once joined: its inviter when the user is invited, the invite's own member
    /// event carried `is_direct: true`, the inviter is known, and no `m.direct` entry names the room yet.
    static func pendingListing(of room: RoomId, account: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> DirectListing {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            meta.ownMembership == .invited, let invite = try txn.query(SummaryInputSQL.invite, nid).first, invite.kind == .invite,
            let inviterNid = invite.inviter, case .interned(let inviter) = try txn.identifier(of: inviterNid), inviter != account
        else {
            return .notNeeded
        }
        let own = StrippedState(bytes: invite.stripped).content(type: StateTypes.member, stateKey: account.rawValue)
        guard let own, (try? MemberContent(json: own))?.isDirect == true, try txn.query(SummaryInputSQL.directEntry, room.rawValue).isEmpty,
            try !HeldDirectChats.isHeld(nid, in: txn)
        else {
            return .notNeeded
        }
        return .under(inviter, inviterNid: inviterNid, room: room, roomNid: nid)
    }

    /// Queues the `m.direct` edit of `listing` (or, for a guest, holds the chat locally) when `decision` moved the user
    /// into `joined`; a decision that left the membership alone (the other path already applied the join) does nothing.
    static func list(
        _ listing: DirectListing, after decision: OwnMembershipDecision, acceptance: DirectAcceptance, documents: SharedDocumentImport,
        trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .under(let inviter, let inviterNid, let room, let roomNid) = listing, case .transition(let transition) = decision,
            transition.entersJoined
        else {
            return
        }
        switch acceptance {
        case .listedInAccountData:
            break
        case .heldLocally:
            try HeldDirectChats.hold(room: roomNid, roomId: room, inviter: inviterNid, in: &txn)
            return
        }
        let edit: KeyedDocumentEdit
        do {
            edit = try KeyedDocumentEdit(.direct(.add(inviter, room)))
        } catch {
            Log.sync.error("accepted direct invite not listed in m.direct: the edit could not be built")
            return
        }
        _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: trace), in: &txn)
    }
}

/// The `m.direct` entry an accepted invite needs.
enum DirectListing: Sendable, Equatable {
    /// None: not a direct invite, or one `m.direct` (or a held row) already names.
    case notNeeded
    /// The room, listed under its inviter, with both integers.
    case under(UserId, inviterNid: UserNid, room: RoomId, roomNid: RoomNid)
}

/// How an accepted direct invite stays direct (DC 9.5, 9.10).
package enum DirectAcceptance: Sendable, Equatable {
    /// Listed in `m.direct` through a shared-document edit: a full account.
    case listedInAccountData
    /// Held locally in `direct_held`: a guest.
    case heldLocally
}
