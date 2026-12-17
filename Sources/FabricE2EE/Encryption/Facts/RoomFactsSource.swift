package import FabricCore
package import FabricProtocol
package import FabricStore

/// The room facts the encryption service reads inside its transactions (EI 1.17, 5.2 D1; backbone 10.2, G2):
/// the room's sticky encryption state, who receives its keys, its history visibility and this account's own
/// membership.
///
/// Declared here, at the lowest consuming level, and implemented by DC over its room state (`RoomFacts`), so
/// the decision and the send read one source (C35, C50). Every answer keeps unknown apart from absent
/// (backbone 5.5): a member list that is not complete is `unknown`, never an empty list, and an encryption
/// state never seen is `unknown`, never `unencrypted`. Our own membership changes are applied to the member
/// list by DC as soon as they are known (Law 16), so the first message after creating a DM or inviting
/// someone includes them (C38).
///
/// ```swift
/// switch try facts.encryption(of: room, in: snapshot) {
/// case .encrypted(let parameters, _): ...
/// case .unencrypted, .unknown: ...
/// }
/// ```
package protocol RoomFactsSource: Sendable {
    /// The room's sticky encryption state, including how the absence of encryption was confirmed.
    func encryption<T: ReadableTransaction & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> RoomEncryption
    /// The users an encrypted event's key goes to: the joined members, plus the invited ones when the history
    /// visibility lets them read the event, from a complete member list only.
    func recipients<T: ReadableTransaction & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> Knowledge<ShareRecipients>
    /// The room's `m.room.history_visibility`; `confirmedAbsent` means the spec default `shared` applies.
    func historyVisibility<T: ReadableTransaction & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> Knowledge<HistoryVisibility>
    func ownMembership<T: ReadableTransaction & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> Knowledge<OwnMembershipFact>
    /// The live state refresh the room's key decisions wait for: a stream delta's `state_after` lagged its own timeline
    /// for a member or the history visibility (DC 6.10), so `recipients` and `historyVisibility` read unknown until the
    /// refresh's snapshot lands; `nil` when they wait for none. A history share waits for it (EI 1.30). No default: a
    /// conformance that forgot it would silently answer none (2026-11-15 audit, B2).
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID?
}

/// The users who receive a room's keys (EI 1.17).
package struct ShareRecipients: Sendable, Equatable {
    /// Joined members.
    package let joined: [UserId]
    /// Invited members, when the history visibility lets them read the event.
    package let invited: [UserId]

    /// Recipients from their parts.
    package init(joined: [UserId], invited: [UserId]) {
        self.joined = joined
        self.invited = invited
    }

    /// Every recipient once, joined members first, each list in its given order.
    package var users: [UserId] {
        var seen = Set<UserId>()
        return (joined + invited).filter { seen.insert($0).inserted }
    }
}
