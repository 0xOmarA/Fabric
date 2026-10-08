internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore

/// The prerequisites of a send's key shares that do not wait on a bound (EI 1.17): the identity gate, the
/// encryption decision, our own join, a complete member list, the recipients' identity pins (C69) and the
/// homeserver's time; met, they yield what the sharing steps need.
///
/// ```swift
/// switch try SharePrerequisites(context: context).check(room: room, purpose: purpose, in: &txn) {
/// case .unmet(let preparation): return preparation
/// case .met(let inputs): ...
/// }
/// ```
struct SharePrerequisites {
    /// The facts, policy and clocks.
    let context: EncryptionContext

    /// Checks every prerequisite in order.
    func check(room: RoomId, purpose: SendPurpose, in txn: inout WriteTransaction) throws(StoreFailure) -> PrerequisiteCheck {
        switch try IdentityBindingStore.binding(in: txn) {
        case .unbound:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; nothing can be encrypted"))
        case .bound(let binding):
            guard binding.gate == .confirmed else {
                return .unmet(.waiting(.gateUnconfirmed, recheck: .onStoreChange))
            }
        }
        let decision = EncryptionDecision.forMessages(try context.facts.encryption(of: room, in: txn))
        guard case .encrypt(let settings) = decision else {
            return .unmet(.notEncrypted(decision))
        }
        guard case .known(.joined) = try context.facts.ownMembership(of: room, in: txn) else {
            return .unmet(.waiting(.ownMembershipPending, recheck: .onStoreChange))
        }
        guard case .known(let recipients) = try context.facts.recipients(of: room, in: txn) else {
            return .unmet(.waiting(.membersIncomplete, recheck: .onStoreChange))
        }
        let users = try named(Self.users(of: recipients, for: purpose, own: context.device.user), in: &txn)
        if case .roomEvent = purpose, case .blocked(let block) = try pinBlock(of: users, in: txn) {
            return .unmet(.blocked(block))
        }
        guard case .known(let now) = context.homeserverClock.now() else {
            return .unmet(.waiting(.homeserverTimeUnknown, recheck: .onStoreChangeOrAfter(.seconds(1))))
        }
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.olm_account has no row; nothing can be encrypted"))
        }
        let own = OwnSessionIdentity(
            user: context.device.user, device: context.device.device, curve25519: account.secrets.identityKey.publicKey,
            ed25519: account.secrets.signingKey.publicKey)
        return .met(
            ShareInputs(
                settings: settings, users: users, now: now,
                history: Self.sharedHistory(try context.facts.historyVisibility(of: room, in: txn)),
                policy: try context.policy.policy(for: room, in: txn), own: own))
    }

    /// The users a send of `purpose` shares with: the room's recipients for an ordinary event; this account and
    /// the peer for verification, which never depends on the room's other members (EI 1.18).
    static func users(of recipients: ShareRecipients, for purpose: SendPurpose, own: UserId) -> [UserId] {
        switch purpose {
        case .roomEvent:
            recipients.users
        case .verification(let peer):
            own == peer ? [own] : [own, peer]
        }
    }

    /// The `shared_history` flag a session created under `visibility` carries (spec "Shareable encryption
    /// sessions"): shared for `shared` and `world_readable` (and the `shared` default when the state is absent),
    /// not shared otherwise, including while the visibility is unknown, which can only share less.
    static func sharedHistory(_ visibility: Knowledge<HistoryVisibility>) -> SharedHistory {
        switch visibility {
        case .known(.shared), .known(.worldReadable), .confirmedAbsent: .shared
        case .known(.joined), .known(.invited), .known(.unknown), .unknown, .unavailable: .notShared
        }
    }

    /// The pin block a room event in `room` meets now (C69), by the rule `check` parks a send on, so
    /// `BlockedSendRelease` reopens exactly the sends `check` would let through. A member list that is not complete
    /// proves no block: `check` waits for the list and decides again before anything is shared.
    func pinBlock(room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> PolicyBlockCheck {
        guard case .known(let recipients) = try context.facts.recipients(of: room, in: txn) else {
            return .clear
        }
        return try pinBlock(of: try named(Self.users(of: recipients, for: .roomEvent, own: context.device.user), in: &txn), in: txn)
    }

    /// The block the pins of `users` other than this account put on a room event (EI 1.18): this account's own
    /// identity never blocks its sends.
    private func pinBlock(of users: [UserNamed], in txn: borrowing WriteTransaction) throws(StoreFailure) -> PolicyBlockCheck {
        try IdentityStandings.block(for: users.filter { $0.id != context.device.user }, in: txn)
    }

    /// `users` with their interned integers.
    private func named(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) -> [UserNamed] {
        try users.map { user throws(StoreFailure) in UserNamed(id: user, nid: try txn.intern(user)) }
    }
}

/// Whether the prerequisites hold.
enum PrerequisiteCheck: Sendable {
    /// A prerequisite is missing; the send gets this preparation.
    case unmet(SharePreparation)
    /// Every prerequisite holds.
    case met(ShareInputs)
}

/// What the sharing steps need once the prerequisites hold.
struct ShareInputs: Sendable {
    /// The room's Megolm settings.
    let settings: MegolmSettings
    /// The users the key goes to.
    let users: [UserNamed]
    /// The homeserver's time.
    let now: ServerInstant
    /// The shared-history flag a session created now carries.
    let history: SharedHistory
    /// The policy for ordinary events.
    let policy: SharingPolicy
    /// This device as the session's creator.
    let own: OwnSessionIdentity
}
