package import FabricCore
package import FabricProtocol
package import FabricStore

/// What every key write of one application shares.
package struct StateWriteContext: Sendable {
    /// The room.
    package let room: RoomId
    /// Its integer.
    package let nid: RoomNid
    /// The commit the transaction will commit as.
    package let commit: CommitSeq
    /// The rules content is validated with.
    package let rules: StateValidationRules
    /// Whether newer stream values are protected.
    package let protection: SnapshotProtection
    /// How the events reached the store, for `event.first_arrival`.
    package let arrival: StateEventArrival
    /// The evidence a valid `m.room.encryption` records.
    package let evidence: EncryptionEvidence

    /// A context from its parts.
    package init(
        room: RoomId, nid: RoomNid, commit: CommitSeq, rules: StateValidationRules, protection: SnapshotProtection,
        arrival: StateEventArrival, evidence: EncryptionEvidence
    ) {
        self.room = room
        self.nid = nid
        self.commit = commit
        self.rules = rules
        self.protection = protection
        self.arrival = arrival
        self.evidence = evidence
    }
}

/// Whether a snapshot may overwrite keys the stream wrote (DC 6.5 "Stream wins per key").
package enum SnapshotProtection: Sendable, Hashable {
    /// The sync stream itself: every key is written.
    case none
    /// A snapshot fetched outside the stream (bootstrap chunk, `GET /state`, member lookups): a key the
    /// stream wrote after the commit at which the request was issued keeps the stream's value.
    case streamWins(issuedAt: CommitSeq)
}

/// How a state event first reached the store: the codes of DC 7.6 `Arrival` that state application uses.
package enum StateEventArrival: Sendable, Hashable {
    /// An incremental sync response observed continuously for at most 120 s.
    case liveSync
    /// Any other incremental sync response.
    case catchUpSync
    /// The skeleton, a bootstrap chunk or a full `GET /state` snapshot.
    case snapshot
    /// A single state event fetched by key.
    case fetchedById

    /// The persisted `event.first_arrival` code.
    var code: Int64 {
        switch self {
        case .liveSync: 1
        case .catchUpSync: 2
        case .snapshot: 3
        case .fetchedById: 6
        }
    }

    /// The arrival of a sync batch of `kind`.
    package init(_ kind: SyncBatchKind) {
        switch kind {
        case .skeleton: self = .snapshot
        case .incremental(.continuous(let span)) where span <= .seconds(120): self = .liveSync
        case .incremental: self = .catchUpSync
        }
    }
}

/// What writing one key did.
package enum KeyWriteOutcome: Sendable, Hashable {
    /// The key was written.
    case written(KeyWrite)
    /// A newer stream value was kept (`streamWins`).
    case kept
    /// The event was not applied.
    case skipped(StateSkipReason)
}

/// The effects of one written key.
package struct KeyWrite: Sendable, Hashable {
    /// The stored validity.
    package let validity: FabricStore.StateContentValidity
    /// The member index change, for a member key whose indexed membership changed.
    package let member: MemberChange?
    /// The encryption observation's result, for the room's `m.room.encryption`.
    package let encryption: EncryptionChange?
}

/// A change of one member's indexed membership: the input of EI's tracking (`CryptoIngest.applyMembershipChanges`,
/// EI 1.14).
package struct MemberChange: Sendable, Hashable {
    /// The member.
    package let user: UserId
    /// The index row before.
    package let before: MemberIndexState
    /// The index row after.
    package let after: MemberIndexState
}

/// One member's row of `room_member`.
package enum MemberIndexState: Sendable, Hashable {
    /// No row: no member event, or one that reads as absent.
    case absent
    /// The membership the current member event states.
    case present(Membership)

    /// Whether the row counts in `room_member_count`: a joined or invited member.
    var isJoinedOrInvited: Bool {
        switch self {
        case .present(.join), .present(.invite): true
        case .present(.knock), .present(.leave), .present(.ban), .present(.unknown), .absent: false
        }
    }
}

/// What a state item says as a member event.
enum MemberReading {
    /// Not an `m.room.member` event.
    case notMember
    /// A member key that is not a user ID: the key reads as absent.
    case invalidKey
    /// A member event of `user`, with its content when it decodes.
    case member(UserId, MemberContent?)

    /// The reading of `item`.
    init(_ item: StateItem) {
        guard item.isMember else {
            self = .notMember
            return
        }
        guard let user = try? UserId(item.stateKey.rawValue) else {
            self = .invalidKey
            return
        }
        guard case .decoded(let view) = item.content else {
            self = .member(user, nil)
            return
        }
        self = .member(user, try? MemberContent(json: view))
    }
}

/// Index codes from member event content.
extension Membership {
    /// The index code of a member event's `membership`.
    init(_ state: MembershipState) {
        switch state {
        case .join: self = .join
        case .invite: self = .invite
        case .knock: self = .knock
        case .leave: self = .leave
        case .ban: self = .ban
        case .unknown: self = .unknown
        }
    }
}
