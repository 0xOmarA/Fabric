internal import FabricCore
internal import FabricStore

/// Whether a prepared session may still encrypt, observed in `encrypt`'s own transaction (EI 1.19).
///
/// Some triggers are marked `retiring` eagerly by the transaction that applies them (a boot-session change, a
/// leave or a limited non-join, the message limit). The others are not applied by any transaction of the
/// encryption service: time passes without a commit, a `/keys/query` deletes a device or publishes an identity
/// the policy now excludes, and DC applies a new history visibility. A send held between `prepareShares` and
/// `encrypt` would otherwise encrypt with the old session after them, handing the message to a deleted or
/// excluded device or putting it in a `shared_history` session. So `encrypt` observes those triggers itself,
/// with the same tests `prepareShares` applies (`OutboundLifecycle.trigger` and `ShareReconciler.rotation`),
/// and the transaction that observes one marks the row retiring, which keeps the retiring mark the single state
/// that makes a session unusable.
///
/// The recipient test covers the devices the session's shares say may hold the key, checked against their
/// current listing and the policy; a recipient who left is marked eagerly by the membership step, so the room's
/// member list is not needed here. When the homeserver's time is unknown (after a relaunch, before the first
/// response), the period cannot be checked, so the session is not used: the send prepares again, which waits for
/// the time; while the Mac's clock stands in, the period is told as `SessionAging` says.
///
/// ```swift
/// switch try PreparedSessionCheck(context: context).standing(of: stored, room: room, purpose: purpose, in: &txn) {
/// case .usable: ...
/// case .retire(let trigger): ...                 // mark retiring, refuse
/// case .homeserverTimeUnknown: ...               // refuse
/// }
/// ```
struct PreparedSessionCheck {
    /// The facts, policy and clocks the triggers read.
    let context: EncryptionContext

    /// The standing of `stored`, the room's active session, for a send of `purpose`.
    func standing(of stored: StoredOutboundSession, room: RoomId, purpose: SendPurpose, in txn: inout WriteTransaction)
        throws(StoreFailure) -> PreparedStanding
    {
        guard let aging = SessionAging(reading: context.homeserverClock.reading(), standIns: context.standIns) else {
            return .homeserverTimeUnknown
        }
        let history = HistorySharingRule.sessions(under: try context.facts.historyVisibility(of: room, in: txn))
        if let trigger = OutboundLifecycle.trigger(of: stored, history: history, aging: aging) {
            return .retire(trigger)
        }
        if case .roomEvent = purpose,
            case .blocked = try SharePrerequisites(context: context).pinBlock(room: room, in: &txn)
        {
            return .retire(.recipientNoLongerQualifies)
        }
        let rows = try KeyShareStore.rows(of: try SessionText.of(stored.sessionId), in: txn)
        var users: [UserNamed] = []
        for nid in Set(rows.filter(\.progress.mayHoldKey).map(\.user)) {
            guard case .interned(let id) = try txn.identifier(of: nid) else {
                return .retire(.recipientNoLongerQualifies)
            }
            users.append(UserNamed(id: id, nid: nid))
        }
        let plan = try SharePlanner(own: context.device).plan(
            users, purpose: purpose, policy: try context.policy.policy(for: room, in: txn), unsettled: [], in: txn)
        switch ShareReconciler.rotation(rows: rows, plan: plan, purpose: purpose) {
        case .keep: return .usable
        case .rotate(let trigger): return .retire(trigger)
        }
    }
}

/// What `encrypt` may do with the prepared session.
enum PreparedStanding: Sendable, Equatable {
    /// No trigger holds; the session encrypts.
    case usable
    /// This trigger holds; the row is marked retiring and the send prepares again.
    case retire(RotationTrigger)
    /// The homeserver's time is unknown, so the period cannot be checked; the send prepares again.
    case homeserverTimeUnknown
}
