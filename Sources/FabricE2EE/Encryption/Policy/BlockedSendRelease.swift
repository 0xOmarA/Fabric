internal import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// Reopens the sends a settled identity pin no longer blocks (EI 1.18, C69): a send whose recipients' pins
/// blocked it parks `blockedByPolicy` and holds its room lane until the user acknowledges the change or verifies
/// the user, and the transaction that settles the pin reopens it here, so the send and the sends queued behind it
/// go out without a manual retry (PN-S50: acknowledging in the app sends a parked notification reply).
///
/// A parked send is reopened only when the pins of its room's recipients block nothing any more, by the rule
/// `prepareShares` parks on (`SharePrerequisites.pinBlock`): a send another user still blocks stays parked, so
/// its not-sent alert is neither withdrawn nor raised again. The reopened send runs `prepareShares` again and
/// decides from the store as it is then. The sends name their room by their lane (DC's room and call lanes), so
/// nothing about the block is stored besides the park.
///
/// ```swift
/// if case .written = try IdentityPins.acknowledge(bob, in: &txn) {
///     try release.release(in: &txn)
/// }
/// ```
package struct BlockedSendRelease: Sendable {
    /// The prerequisite rule `prepareShares` blocks a send on.
    private let prerequisites: SharePrerequisites
    /// Reopens a parked intent.
    private let control: IntentControl

    /// A release reading `context`'s room facts, reopening intents of `kinds`.
    package init(context: EncryptionContext, kinds: IntentKindRegistry) {
        prerequisites = SharePrerequisites(context: context)
        control = IntentControl(kinds: kinds)
    }

    /// Reopens every send parked `blockedByPolicy` whose room's pins no longer block it; returns the reopened
    /// intents, oldest first.
    @discardableResult
    package func release(in txn: inout WriteTransaction) throws(StoreFailure) -> [IntentID] {
        var verdicts: [RoomId: PolicyBlockCheck] = [:]
        var reopened: [IntentID] = []
        for header in try txn.query(PolicyParkedQuery.parked, NoBindings()) {
            guard case .known(.blockedByPolicy) = header.parkReason, let room = Self.room(of: header.lane) else {
                continue
            }
            let verdict: PolicyBlockCheck
            if let known = verdicts[room] {
                verdict = known
            } else {
                verdict = try prerequisites.pinBlock(room: room, in: &txn)
                verdicts[room] = verdict
            }
            guard case .clear = verdict, case .reopened = try control.reopen(header.id, in: &txn) else {
                continue
            }
            reopened.append(header.id)
        }
        if !reopened.isEmpty {
            Log.crypto.info("\(reopened.count, privacy: .public) sends blocked by an identity change reopened")
        }
        return reopened
    }

    /// The room a send's lane names: DC's room-event sends run on the room's lane or on a call's lane (DC 12.1);
    /// no other lane carries a send `prepareShares` can block (a verification lane's sends share for
    /// `SendPurpose.verification`, which no pin blocks).
    private static func room(of lane: StoredLane) -> RoomId? {
        guard case .serial(let text, _) = lane, let key = try? LaneKey(encoded: text) else {
            return nil
        }
        switch key {
        case .room(let room), .call(let room, _): return room
        case .verification, .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration, .identityGate, .signatureUploads: return nil
        }
    }
}

/// The parked intents, oldest first.
private enum PolicyParkedQuery: StoreQuery {
    /// State 3 (parked).
    case parked

    /// No parameters.
    typealias Bindings = NoBindings
    /// One header.
    typealias Row = IntentHeader

    /// The SQL; served by `intent_runnable`, whose first column is the state.
    var sql: StaticString {
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace
        FROM intent WHERE state = 3 ORDER BY created_commit, intent_id
        """
    }
    /// `work`, whose table it reads.
    var module: SchemaModuleID { WorkModule.id }
}
