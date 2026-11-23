internal import FabricCore
internal import FabricCrypto
internal import FabricStore
internal import os

/// The outbound Megolm lifecycle (EI 1.19): a room's session is kept, or replaced at `prepareShares`, and only
/// there.
///
/// | Trigger | Source |
/// |---------|--------|
/// | the row is marked `retiring` (a boot-session change, a leave or a limited non-join, the message limit) | 1.7, S5 |
/// | `messages ≥ rotation_period_msgs` | spec |
/// | homeserver time ≥ `created_at + rotation_period_ms`, or the age unknown while the Mac's clock stands in (`SessionAging`) | spec, E9 |
/// | a device that may hold the key no longer qualifies (left, deleted, keys changed, newly excluded) | spec, 1.18 |
/// | the history visibility crossed the `shared_history` boundary | S5 |
///
/// Every trigger marks the row `retiring` in the transaction that observes it, before the replacement, so the
/// state `encrypt` checks is the same whatever the trigger was; the triggers no other transaction marks (the
/// period, the `shared_history` boundary, a recipient that no longer qualifies) are also observed by `encrypt`
/// itself through `PreparedSessionCheck`, so a send held between `prepareShares` and `encrypt` never uses a
/// session one of them invalidated. Replacement discards the row and creates a new session; the replaced session's
/// shares and deferred recipients go with it unless a device is still owed its key (a share `pending`, or
/// `withheldRetrying` after an `m.no_olm`) or a recipient is deferred, in which case the session is kept in
/// `retired_outbound` with those rows until they are delivered, at most a week (`RetiredOutboundStore`, the audit's
/// A-1). The new session's index-0 key is stored for late shares, the own inbound
/// copy is inserted with provenance `ownOutbound` and the room's shared-history flag, and the custody watermark
/// advances (EI 1.7).
///
/// ```swift
/// let session = try lifecycle.ensure(room: room, settings: settings, history: .shared, recipients: check, aging: aging, in: &txn)
/// ```
struct OutboundLifecycle {
    /// This device, the creator of every outbound session.
    let own: OwnSessionIdentity

    /// The room's usable session: the stored one when no trigger holds, otherwise a new one.
    func ensure(
        room: RoomId, settings: MegolmSettings, history: SharedHistory, recipients: SessionRecipientsCheck, aging: SessionAging,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EnsuredSession {
        let roomNid = try txn.intern(room)
        if case .found(let stored) = try OutboundMegolmStore.session(for: roomNid, in: txn) {
            let id = try SessionText.of(stored.sessionId)
            let rows = try KeyShareStore.rows(of: id, in: txn)
            let trigger = Self.trigger(of: stored, history: history, aging: aging) ?? recipients.check(rows)
            guard let trigger else {
                return EnsuredSession(session: stored, origin: .kept)
            }
            Log.crypto.notice("outbound session of a room rotates: \(trigger.name, privacy: .public)")
            try OutboundMegolmStore.markRetiring(room: roomNid, in: &txn)
            try OutboundMegolmStore.discard(room: roomNid, in: &txn)
            try Self.retire(stored, id: id, rows: rows, room: room, now: aging.now, in: &txn)
        }
        return EnsuredSession(
            session: try create(room: room, nid: roomNid, settings: settings, history: history, aging: aging, in: &txn), origin: .created)
    }

    /// Retires the replaced session `stored`: when a device is still owed its key (a share `pending`, or `withheldRetrying`
    /// after an `m.no_olm` that said the key follows), a device refused as unverified may still qualify (`mayCatchUp`, EI
    /// 1.18), a recipient is deferred, or a device was sent its key (`encrypted`, `sent`), the session is kept in
    /// `retired_outbound` with those rows, so a late share can still give each its key from its recorded index (the
    /// audit's A-1), and a device it was sent to that lost it and asks again gets it again (the lead's item 2 of
    /// 2026-11-23: `CryptoIngest.askedAgain`, `ChannelRepair`); every other row of it goes. Retired sessions of the room older than `RetiredOutboundStore.bound` go,
    /// with their rows.
    private static func retire(
        _ stored: StoredOutboundSession, id: FabricCore.MegolmSessionId, rows: [KeyShareRow], room: RoomId, now: ServerInstant, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for old in try RetiredOutboundStore.sessions(of: stored.room, in: txn) where old.retiredAt.advanced(by: RetiredOutboundStore.bound) <= now {
            Log.crypto.notice("a retired outbound session's owed keys expired undelivered")
            try RetiredOutboundStore.discard(old.session, room: room, in: &txn)
        }
        let owed = rows.filter(\.progress.isOwed)
        let refused = rows.filter(\.progress.mayCatchUp)
        let deferred = try DeferredRecipientStore.recipients(of: id, in: txn)
        let given = rows.filter(\.progress.wasGiven)
        guard !owed.isEmpty || !refused.isEmpty || !deferred.isEmpty || !given.isEmpty else {
            try KeyShareStore.deleteSession(id, room: room, in: &txn)
            try DeferredRecipientStore.deleteSession(id, room: room, in: &txn)
            return
        }
        for row in rows where !row.progress.isOwed && !row.progress.mayCatchUp && !row.progress.wasGiven {
            try KeyShareStore.delete(user: row.user, device: row.device, session: id, room: room, in: &txn)
        }
        try RetiredOutboundStore.keep(stored, retiredAt: now, in: &txn)
        // A device refused here may have qualified while the key was only marked for replacement, when its late share found
        // nothing to do: now that the session is a kept replaced one, its people are marked again for the catch-up (EI 1.18).
        try ShareCatchUp.mark(Array(Set(refused.map(\.user))), in: &txn)
        Log.crypto.notice(
            "a replaced outbound session is kept for \(owed.count, privacy: .public) owed devices, \(refused.count, privacy: .public) refused devices that may qualify, \(deferred.count, privacy: .public) deferred users and \(given.count, privacy: .public) devices it was sent to"
        )
    }

    /// The trigger the stored row itself shows, if any.
    static func trigger(of stored: StoredOutboundSession, history: SharedHistory, aging: SessionAging) -> RotationTrigger? {
        if stored.retirement == .retiring {
            return .retiringMark
        }
        if stored.messages >= stored.rotation.messageLimit {
            return .messageLimit
        }
        if aging.periodElapsed(of: stored) {
            return .periodElapsed
        }
        if stored.sharedHistory != history {
            return .sharedHistoryChanged
        }
        return nil
    }

    /// Creates and stores a new session for `room`, with its own inbound copy.
    private func create(
        room: RoomId, nid: RoomNid, settings: MegolmSettings, history: SharedHistory, aging: SessionAging,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StoredOutboundSession {
        let state: MegolmOutboundState
        let initialKey: MegolmSessionKey
        let rotation: RotationSettings
        do {
            state = try Megolm.newOutbound()
            initialKey = try Megolm.sessionKey(state)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.outbound session could not be created"))
        }
        do {
            rotation = try RotationSettings(
                periodMilliseconds: settings.limits.periodMilliseconds, messageLimit: settings.limits.messageLimit)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.rotation limits are not positive"))
        }
        _ = try OutboundMegolmStore.create(
            NewOutboundSession(
                room: nid, state: state, initialKey: initialKey, createdAt: aging.creationStamp, rotation: rotation, sharedHistory: history),
            in: &txn)
        aging.created(state.sessionId)
        if case .confirmedAbsent = try InboundMegolmStore.session(state.sessionId, in: txn) {
            _ = try InboundMegolmStore.insert(
                NewInboundSession(
                    state: Megolm.inbound(fromOutbound: state), room: nid,
                    sender: InboundSender(curve: own.curve25519, user: try txn.intern(own.user), claimedEd25519: own.ed25519),
                    provenance: SessionProvenance.ownOutbound.stored, sharedHistory: history),
                in: &txn)
        }
        guard case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn) else {
            throw missingRow("outbound_megolm")
        }
        Log.crypto.info("outbound session created for a room")
        return stored
    }
}

/// This device's identity as the creator of outbound sessions.
struct OwnSessionIdentity: Sendable {
    /// The account's user.
    let user: UserId
    /// The device ID, named in every `m.room.encrypted`.
    let device: DeviceId
    /// The device's identity key (`sender_key`, the own inbound copy's creator).
    let curve25519: Curve25519PublicKey
    /// The device's signing key (the own inbound copy's claimed key).
    let ed25519: Ed25519PublicKey
}

/// How the stored session's shares are checked against the current recipients.
struct SessionRecipientsCheck: Sendable {
    /// The test over the session's share rows.
    let check: @Sendable ([KeyShareRow]) -> RotationTrigger?

    /// A check of the rows against `plan` for `purpose`.
    init(plan: SharePlan, purpose: SendPurpose) {
        check = { rows in
            switch ShareReconciler.rotation(rows: rows, plan: plan, purpose: purpose) {
            case .keep: nil
            case .rotate(let trigger): trigger
            }
        }
    }
}

/// The session `ensure` returned.
struct EnsuredSession: Sendable {
    /// The session.
    let session: StoredOutboundSession
    /// Whether it existed or was created now.
    let origin: SessionOrigin
}

/// Whether a session existed before `ensure`.
enum SessionOrigin: Sendable, Equatable {
    /// The stored session was kept.
    case kept
    /// A new session was created in this transaction.
    case created
}

/// Why an outbound session is replaced (EI 1.19).
enum RotationTrigger: Sendable, Equatable {
    /// The row was marked retiring by an earlier transaction.
    case retiringMark
    /// The session encrypted as many messages as the room allows.
    case messageLimit
    /// The session is older than the room's period on the homeserver's clock.
    case periodElapsed
    /// The history visibility crossed the `shared_history` boundary.
    case sharedHistoryChanged
    /// A device that may hold the key no longer qualifies.
    case recipientNoLongerQualifies
    /// A verification send found a session that withheld the key from a device it must reach.
    case verificationNeedsAnotherSession

    /// The trigger's name for the log.
    var name: String {
        switch self {
        case .retiringMark: "retiring mark"
        case .messageLimit: "message limit"
        case .periodElapsed: "period elapsed"
        case .sharedHistoryChanged: "shared history changed"
        case .recipientNoLongerQualifies: "recipient no longer qualifies"
        case .verificationNeedsAnotherSession: "verification needs another session"
        }
    }
}
