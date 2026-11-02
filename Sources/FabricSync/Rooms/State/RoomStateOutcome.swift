internal import FabricCore
internal import FabricStore

/// What applying one room's state did, for the batch applier's follow-up work (DC 6.4 step 5): EI's member
/// tracking, the own-membership verification read, the state refresh intent and the encryption warning.
///
/// ```swift
/// let outcome = try ingest.apply(delta, from: .stream(kind), in: &txn)
/// try crypto.applyMembershipChanges(MembershipChanges(outcome.memberChanges), room: delta.room, in: &txn)
/// if case .mismatch(let mismatch) = outcome.membership { /* ensure the verification intent */ }
/// if case .needed = outcome.refresh { /* ensure sync.refreshRoomState */ }
/// ```
package struct RoomStateOutcome: Sendable, Equatable {
    /// What happened to the user's own membership.
    package let membership: OwnMembershipDecision
    /// Members whose indexed membership changed, in application order.
    package let memberChanges: [MemberChange]
    /// The room's encryption before and after.
    package let encryption: EncryptionTrail
    /// Whether the room needs `sync.refreshRoomState` (DC 9.1).
    package let refresh: StateRefreshNeed
    /// Events of the state sections that were not applied, with why.
    package let skipped: [StateSkipReason]
    /// Keys a snapshot left alone because the stream wrote them after its request (`streamWins` only).
    package let keptStreamKeys: Int
    /// What a stream delta shows of the member list the store holds after it (DC 6.10); `consistent` for a snapshot
    /// fetched outside the stream.
    package let memberList: MemberListEvidence
    /// Members a stream delta's timeline shows leaving, kicked or banned while its `state_after` lags and the member
    /// index keeps them joined or invited (DC 6.10): no row changed, so they are not `memberChanges`, but EI retires the
    /// room's outbound session for them as for a departure the block carries (`CryptoIngest.applyMembershipChanges`, S5).
    package let laggingDepartures: [MemberChange]

    /// An outcome from its parts.
    package init(
        membership: OwnMembershipDecision, memberChanges: [MemberChange], encryption: EncryptionTrail, refresh: StateRefreshNeed,
        skipped: [StateSkipReason], keptStreamKeys: Int, memberList: MemberListEvidence, laggingDepartures: [MemberChange]
    ) {
        self.membership = membership
        self.memberChanges = memberChanges
        self.encryption = encryption
        self.refresh = refresh
        self.skipped = skipped
        self.keptStreamKeys = keptStreamKeys
        self.memberList = memberList
        self.laggingDepartures = laggingDepartures
    }
}

/// What applying one state part of an oversized room did (DC 6.4 step 5a).
package struct StatePartOutcome: Sendable, Equatable {
    /// Members whose indexed membership changed in this part: the input of this part's
    /// `CryptoIngest.applyMembershipChanges` (EI 1.14).
    package let memberChanges: [MemberChange]
    /// The room's encryption after the part (the first part carries the non-member state).
    package let encryption: RoomEncryption
    /// Events of the part that were not applied, with why.
    package let skipped: [StateSkipReason]
}

/// A room's encryption on both sides of one application; a downgrade appears as `after` carrying
/// `encryptionStateMissingOrInvalid` while `before` did not (`RoomAnomaly.encryptionDowngrade`, DC 6.9).
package struct EncryptionTrail: Sendable, Hashable {
    /// The value before.
    package let before: RoomEncryption
    /// The value after.
    package let after: RoomEncryption

    /// A trail from its parts.
    package init(before: RoomEncryption, after: RoomEncryption) {
        self.before = before
        self.after = after
    }

    /// Whether this application newly observed a downgrade of an encrypted room.
    package var downgradeObserved: Bool {
        switch (before, after) {
        case (.encrypted(_, .encryptionStateMissingOrInvalid), _): false
        case (_, .encrypted(_, .encryptionStateMissingOrInvalid)): true
        case (_, .unknown), (_, .unencrypted), (_, .encrypted(_, .none)): false
        }
    }
}

/// What a stream delta shows of the room's member list once its state is written (DC 6.10), whatever the list's
/// coverage: a delta applied in state parts finds the list partial, which its first part marked, and the coverage
/// kept from before that part comes back only when the delta shows nothing stale (DC 6.7).
package enum MemberListEvidence: Sendable, Hashable {
    /// Nothing in the delta says the list misses a member change.
    case consistent
    /// The list misses a member change: the delta's member counts exceed the list's, or its `state_after` lacks a
    /// member event of its own timeline that the stored key does not hold either.
    case stale
}

/// Whether a joined room's state must be fetched with `GET /state` (`sync.refreshRoomState`, DC 9.1).
package enum StateRefreshNeed: Sendable, Hashable {
    /// The state held is complete enough.
    case notNeeded
    /// The room is joined and its state is stale since its membership epoch began.
    case needed
}
