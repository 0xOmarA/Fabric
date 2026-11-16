internal import FabricCore
package import FabricCrypto
package import FabricStore
internal import os

/// The single upsert every path that delivers a copy of an inbound Megolm session goes through (EI 1.21): direct
/// `m.room_key`, accepted forwards, backup fetch and restore, key import, history bundles, own outbound sessions
/// and retired-store salvage.
///
/// | Case | Result |
/// |------|--------|
/// | No row | Insert. |
/// | Another room, another creating device or owner, or another signing key | Reject, `fault` (two sessions under one ID is forgery). |
/// | Lower first index whose ratchet, advanced to the stored first index, equals the stored ratchet | Replace ratchet, first index and capability; the backup mark resets. |
/// | Lower first index that does not connect | Reject, `fault`; but a direct copy over an unauthenticated held copy replaces it (below). |
/// | Equal or higher first index | Keep the ratchet (a worse copy never replaces a better one, hydrogen-web#116). |
/// | A direct copy whose ratchet does not meet an unauthenticated held copy (from the backup, a forward, a history bundle or an import) | Replace the held ratchet, first index, capability, claimed signing key and provenance with the direct copy's, `fault` log; the session's decrypted events are decrypted again with it, and lose what the replaced copy gave them. |
/// | Provenance | Upgrades only to an authenticated copy (`direct`, `ownOutbound`) whose ratchet connects with the stored one; never downgrades (element-web#14323). |
/// | `shared_history` | An authenticated copy's flag wins; otherwise the flag of the copy that gave the capability. |
///
/// Every accepted delivery, also one that changes nothing, is noted for the waiting lookup (EI 1.20), so a
/// waiting event can never be left behind by a copy that changed nothing; the arrival of a better copy
/// fulfils the session's outstanding key request (EI 1.22). A direct copy whose device list has not arrived
/// that stores, improves or authenticates a session is noted for `PendingEvidence`, so the provenance it leaves
/// is upgraded when the list arrives, also when the session was first held from backup.
extension DecryptionService {
    /// Merges `copy` and notes the session in `waiting` unless the copy was refused.
    func merge(_ copy: InboundCopy, waiting: inout WaitingSessions, in txn: inout WriteTransaction) throws(StoreFailure)
        -> MergeOutcome
    {
        let id = copy.state.sessionId
        let text = try SessionText.of(id)
        let outcome: MergeOutcome
        switch try InboundMegolmStore.session(id, in: txn) {
        case .confirmedAbsent:
            _ = try InboundMegolmStore.insert(
                NewInboundSession(
                    state: copy.state, room: copy.room, sender: copy.sender, provenance: copy.provenance.stored,
                    sharedHistory: copy.sharedHistory),
                in: &txn)
            outcome = .stored
        case .found(let stored):
            outcome = try merge(copy, into: stored, in: &txn)
        }
        switch outcome {
        case .rejected(let rejection):
            Log.crypto.fault(
                "session copy refused (\(cases: rejection)) for \(text.rawValue, privacy: .private(mask: .hash))"
            )
            return outcome
        case .stored, .improved:
            try requests.fulfil(text, in: &txn)
        case .authenticated, .unchanged:
            break
        }
        switch (copy.provenance, outcome) {
        case (.direct(.pendingDevice), .stored), (.direct(.pendingDevice), .improved), (.direct(.pendingDevice), .authenticated):
            try PendingEvidence.note(text, owner: copy.sender.user, in: &txn)
        case (_, .stored), (_, .improved), (_, .authenticated), (_, .unchanged), (_, .rejected):
            break
        }
        waiting.note(text)
        return outcome
    }

    /// Merges `copy` into the held copy `stored` by the rules of the table above.
    private func merge(_ copy: InboundCopy, into stored: StoredInboundSession, in txn: inout WriteTransaction)
        throws(StoreFailure) -> MergeOutcome
    {
        guard stored.room == copy.room else {
            return .rejected(.otherRoom)
        }
        guard stored.sender.curve == copy.sender.curve, stored.sender.user == copy.sender.user else {
            return .rejected(.otherSender)
        }
        guard stored.state.signingKey == copy.state.signingKey else {
            return .rejected(.otherSigningKey)
        }
        let heldProvenance = try SessionProvenance(stored: stored.provenance)
        let replacesHeld = Self.replacesDisjoint(copy.provenance, held: heldProvenance)
        if copy.state.firstKnownIndex < stored.state.firstKnownIndex {
            guard case .connects = Megolm.connection(from: copy.state, to: stored.state) else {
                return replacesHeld ? try replace(held: heldProvenance, with: copy, in: &txn) : .rejected(.disjointRatchet)
            }
            try InboundMegolmStore.replaceRatchet(copy.state, capability: copy.provenance.kind, in: &txn)
            if copy.provenance.isAuthenticated, !heldProvenance.isAuthenticated {
                try InboundSessionWrites.authenticate(copy, in: &txn)
            } else if !heldProvenance.isAuthenticated {
                try InboundSessionWrites.setSharedHistory(copy.sharedHistory, of: copy.state.sessionId, in: &txn)
            }
            return .improved
        }
        guard copy.provenance.isAuthenticated, !heldProvenance.isAuthenticated else {
            return .unchanged
        }
        guard case .connects = Megolm.connection(from: stored.state, to: copy.state) else {
            return replacesHeld ? try replace(held: heldProvenance, with: copy, in: &txn) : .rejected(.disjointRatchet)
        }
        try InboundSessionWrites.authenticate(copy, in: &txn)
        return .authenticated
    }

    /// Whether `copy` replaces a held copy its ratchet does not meet: only a copy that came directly from the session's
    /// creator over the authenticated channel (`direct`), and only over a copy that nothing authenticated. A backup entry,
    /// a forward or an import can be forged by the server (the session's ID and signing key are on every message), so one
    /// that arrives first must not block the creator's own key for good; an authenticated held copy is never replaced.
    private static func replacesDisjoint(_ copy: SessionProvenance, held: SessionProvenance) -> Bool {
        guard case .direct = copy, !held.isAuthenticated else {
            return false
        }
        return true
    }

    /// Replaces the unauthenticated held copy (`held`) of a session with the creator's direct `copy` whose ratchet does not
    /// meet it, and decrypts the session's decrypted events again with it: an event the replaced copy decrypted either
    /// decrypts again with the creator's ratchet, or waits for its key, and keeps nothing the replaced copy gave it.
    private func replace(held: SessionProvenance, with copy: InboundCopy, in txn: inout WriteTransaction) throws(StoreFailure)
        -> MergeOutcome
    {
        let text = try SessionText.of(copy.state.sessionId)
        Log.crypto.fault(
            "session copy from \(held.stored.kind.rawValue, privacy: .public) does not meet its creator's direct key; replaced by it for \(text.rawValue, privacy: .private(mask: .hash))"
        )
        try InboundMegolmStore.replaceRatchet(copy.state, capability: copy.provenance.kind, in: &txn)
        try txn.execute(
            ClaimedKeyUpdate.update, Parameters(copy.sender.claimedEd25519.bytes, copy.state.sessionId.value), effect: .bookkeeping)
        try InboundSessionWrites.authenticate(copy, in: &txn)
        try decryptAgain(text, room: copy.room, sender: copy.sender.user, in: &txn)
        return .improved
    }

    /// Turns every event of `session` back into one waiting for its key: the decrypted ones, their index use released, and
    /// the undecryptable ones whatever the replaced copy made of them, so the caller's waiting lookup decrypts them again
    /// with the session's new ratchet in this transaction (or `e2ee.redecrypt` later).
    private func decryptAgain(_ session: FabricCore.MegolmSessionId, room: RoomNid, sender: UserNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try UndecryptableStore.awaitKeyAgain(session, in: &txn)
        let decrypted = try DecryptedEventStore.senders(of: session, in: txn).map(\.event)
        guard !decrypted.isEmpty else {
            return
        }
        for stored in try sources.events.encryptedEvents(decrypted, in: txn) {
            let event = stored.event
            for use in try DecryptedEventStore.indexUse(of: event.nid, in: txn) {
                try ReplayGuard.release(session: session, index: use.index, in: &txn)
            }
            let scope = DirtyScope.event(stored.room, event.id)
            try DecryptedEventStore.delete(event.nid, effect: .changes([.decryption: [scope]]), in: &txn)
            try UndecryptableStore.record(
                NewUndecryptable(
                    event: event.nid, room: room, session: session, sender: try txn.intern(event.sender), reason: .keyNotYetReceived,
                    priority: .background),
                scope: scope, in: &txn)
        }
        Log.crypto.notice("\(decrypted.count, privacy: .public) events of a replaced session copy are decrypted again")
    }
}

/// Sets one session's claimed signing key.
private enum ClaimedKeyUpdate: StoreStatement {
    /// The update.
    case update

    /// The key and the session ID.
    typealias Bindings = Parameters<[UInt8], String>

    /// The SQL.
    var sql: StaticString { "UPDATE inbound_megolm SET claimed_ed25519 = ?1 WHERE session_id = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A copy of an inbound Megolm session as one delivery path received it. Unloggable: it holds the ratchet.
package struct InboundCopy: Sendable, CustomReflectable {
    /// The copy's ratchet and signing key.
    package let state: MegolmInboundState
    /// The room the session belongs to.
    package let room: RoomNid
    /// The creating device and its owner as the delivering path established them.
    package let sender: InboundSender
    /// Where the copy came from.
    package let provenance: SessionProvenance
    /// Whether its keys may be shared with later joiners.
    package let sharedHistory: SharedHistory

    /// A copy from its parts.
    package init(
        state: MegolmInboundState, room: RoomNid, sender: InboundSender, provenance: SessionProvenance,
        sharedHistory: SharedHistory
    ) {
        self.state = state
        self.room = room
        self.sender = sender
        self.provenance = provenance
        self.sharedHistory = sharedHistory
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// What merging one copy did.
package enum MergeOutcome: Sendable, Equatable {
    /// A new session was stored.
    case stored
    /// The held session now starts earlier.
    case improved
    /// The held session's provenance became authenticated by a connecting direct copy.
    case authenticated
    /// The held copy is as good or better; nothing changed.
    case unchanged
    /// The copy contradicts the held session.
    case rejected(MergeRejection)
}

/// Why a copy contradicts the held session.
package enum MergeRejection: Sendable, Equatable {
    /// It names another room.
    case otherRoom
    /// It names another creating device or owner.
    case otherSender
    /// It has another signing key.
    case otherSigningKey
    /// Its ratchet does not meet the held one.
    case disjointRatchet
}

/// The text form of a FabricCrypto session ID.
enum SessionText {
    /// The text of `id`, which is always a valid opaque identifier (unpadded Base64).
    static func of(_ id: FabricCrypto.MegolmSessionId) throws(StoreFailure) -> FabricCore.MegolmSessionId {
        do {
            return try FabricCore.MegolmSessionId(id.value)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.session id is not opaque text"))
        }
    }
}

/// The provenance and shared-history writes of the merge, beside `InboundMegolmStore`'s ratchet writes.
private enum InboundSessionWrites {
    /// Records the authenticated provenance of `copy`, marking `trust` for the session's owner so readers show
    /// the better authenticity, and its shared-history flag.
    static func authenticate(_ copy: InboundCopy, in txn: inout WriteTransaction) throws(StoreFailure) {
        try SessionAuthenticity.upgrade(copy.state.sessionId, to: copy.provenance, owner: copy.sender.user, in: &txn)
        try setSharedHistory(copy.sharedHistory, of: copy.state.sessionId, in: &txn)
    }

    /// Sets the session's shared-history flag.
    static func setSharedHistory(
        _ flag: SharedHistory, of session: FabricCrypto.MegolmSessionId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(SharedHistoryUpdate.update, Parameters(flag, session.value), effect: .bookkeeping)
    }
}

/// Sets one session's shared-history flag.
private enum SharedHistoryUpdate: StoreStatement {
    /// The update.
    case update

    /// Flag and session ID.
    typealias Bindings = Parameters<SharedHistory, String>

    /// The SQL.
    var sql: StaticString { "UPDATE inbound_megolm SET shared_history = ?1 WHERE session_id = ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
