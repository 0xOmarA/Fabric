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
    /// The room's encryption state as a reader snapshot sees it.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact
    /// The room's encryption state inside the owner's write transaction, its own writes included.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact
    /// The users an encrypted event's key goes to: the joined members, plus the invited ones when the history
    /// visibility lets them read the event, from a complete member list only.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients>
    /// The room's `m.room.history_visibility`; `confirmedAbsent` means the spec default `shared` applies.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<HistoryVisibility>
    /// This account's own membership in the room.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<OwnRoomMembership>
    /// The live state refresh the room's key decisions wait for: a stream delta's `state_after` lagged its own timeline
    /// for a member or the history visibility (DC 6.10), so `recipients` and `historyVisibility` read unknown until the
    /// refresh's snapshot lands; `nil` when they wait for none. A history share waits for it (EI 1.30).
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID?
}

extension RoomFactsSource {
    /// No refresh: facts that never leave a room waiting for one (fixed facts of a test) say so.
    package func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        nil
    }
}

/// What the store knows about a room's encryption: DC's sticky tri-state (DC 9.4, backbone 5.5) in EI's terms.
///
/// There is no boolean on the way to a send: only `unencrypted`, confirmed by a complete source, lets
/// plaintext out (C62, C86, C94); `encrypted` is never left, a later absence of the state event only records a
/// downgrade the room shows as a warning.
package enum RoomEncryptionFact: Sendable, Hashable {
    /// No authoritative source has been seen.
    case unknown
    /// A complete snapshot or the state endpoint showed no valid `m.room.encryption`.
    case unencrypted(confirmedBy: PlaintextConfirmation)
    /// A valid `m.room.encryption` was seen; the parameters are the first event's.
    case encrypted(RoomEncryptionParameters, downgrade: EncryptionDowngrade)
}

/// The parameters of a room's first valid `m.room.encryption` (DC 9.4).
package struct RoomEncryptionParameters: Sendable, Hashable {
    /// The algorithm; one Fabric does not implement stays `unknown(raw)`, so the send is refused, never plain.
    package let algorithm: EncryptionAlgorithm
    /// `rotation_period_ms` as the event stated it.
    package let period: DeclaredRotation
    /// `rotation_period_msgs` as the event stated it.
    package let messages: DeclaredRotation

    /// Parameters from their parts.
    package init(algorithm: EncryptionAlgorithm, period: DeclaredRotation, messages: DeclaredRotation) {
        self.algorithm = algorithm
        self.period = period
        self.messages = messages
    }
}

/// One rotation limit as the room's encryption event stated it; EI clamps it when it creates a session.
package enum DeclaredRotation: Sendable, Hashable {
    /// The event did not state the limit, or stated it in a form that does not decode.
    case specDefault
    /// The integer the event stated.
    case declared(Int64)
}

/// Whether an encrypted room's state event has since gone missing or become invalid (DC 9.4): the room stays
/// encrypted and shows a warning.
package enum EncryptionDowngrade: Sendable, Hashable {
    /// The state event is as it was.
    case none
    /// A complete snapshot lacked it, the state endpoint answered 404, or it became invalid or redacted.
    case stateMissingOrInvalid
}

/// The authoritative evidence behind `unencrypted` (backbone 5.5 `SnapshotRef`): which source confirmed the
/// absence of `m.room.encryption`, and in which commit.
package struct PlaintextConfirmation: Sendable, Hashable {
    /// The source.
    package let evidence: PlaintextEvidence
    /// The commit that recorded it.
    package let commit: CommitSeq

    /// A confirmation from its parts.
    package init(evidence: PlaintextEvidence, commit: CommitSeq) {
        self.evidence = evidence
        self.commit = commit
    }
}

/// Which complete source showed a room without encryption.
package enum PlaintextEvidence: Sendable, Hashable {
    /// A complete state snapshot without the key.
    case completeSnapshot
    /// `GET /rooms/{roomId}/state/m.room.encryption/` answered 404.
    case stateEndpoint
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

/// This account's membership in a room, as the encryption service needs it.
package enum OwnRoomMembership: Sendable, Hashable {
    /// Joined: sends may be shared (C35).
    case joined
    /// Invited, not joined yet.
    case invited
    /// Knocked.
    case knocked
    /// Left, kicked or rejected.
    case left
    /// Banned.
    case banned
}
