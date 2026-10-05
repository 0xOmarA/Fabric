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
/// | Lower first index that does not connect | Reject, `fault`. |
/// | Equal or higher first index | Keep the ratchet (a worse copy never replaces a better one, hydrogen-web#116). |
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
                "session copy refused (\(String(describing: rejection), privacy: .public)) for \(text.rawValue, privacy: .private(mask: .hash))"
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
        if copy.state.firstKnownIndex < stored.state.firstKnownIndex {
            guard case .connects = Megolm.connection(from: copy.state, to: stored.state) else {
                return .rejected(.disjointRatchet)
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
            return .rejected(.disjointRatchet)
        }
        try InboundSessionWrites.authenticate(copy, in: &txn)
        return .authenticated
    }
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
