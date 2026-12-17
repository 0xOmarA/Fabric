internal import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// The identity gate and its rollback containment at an ownership acquisition (EI 1.7).
///
/// PN's ownership coordinator calls `onAcquire(bootSession:in:)` in the owner's first fenced transaction, after
/// the custody check found the store usable. It acts only when the boot session (`kern.bootsessionuuid`,
/// backbone F20) differs from the one the store last handled: it records the new boot session with the gate
/// pending, marks every outbound Megolm session retiring, jumps the one-time-key counter to the next multiple
/// of 2^32 and creates the `e2ee.confirmIdentity` intent, all in that one transaction. Every disk snapshot
/// revert needs a reboot, so a store and Keychain restored together are first acquired in a new boot session:
/// a send prepared before the snapshot finds its session retiring and is re-prepared (`encrypt` throws
/// `sessionReplaced`), and new one-time key IDs stay clear of any ID the discarded timeline uploaded (T1).
/// Handovers and relaunches within one boot session change nothing: no rotation, no request, no gate
/// (attacks R1-P9, R1-B6).
///
/// While the gate is pending, outbound crypto waits (Olm and Megolm encryption, session creation, key
/// generation and upload, signature uploads, secret sends, key forwarding); sync, to-device ingestion and
/// decryption do not. The device bootstrap checklist's `identityGateConfirmed` item (EI 1.12) reads
/// `standing(in:)` and starts the confirmation with `startConfirmation(in:)`, which also covers a new store,
/// created with the gate pending.
///
/// A guest (EI 1.36) has no server marker: its boot-session change makes the same containment writes and then confirms
/// the gate from local evidence in the same transaction, with no intent and no request (`GateEvidence.localEvidence`).
/// A member owner that finds basis `localEvidence` (an upgraded guest) makes the gate pending and ensures the
/// confirmation whatever the boot session, so the account's marker is written once after the upgrade; the confirmation
/// writes basis `serverMarker` (EI 1.7).
///
/// ```swift
/// let gate = IdentityGate(creator: creator)
/// let acquisition = try gate.onAcquire(bootSession: current, evidence: .serverMarker, in: &txn)
/// ```
package struct IdentityGate: Sendable {
    /// Creates the confirmation intent.
    private let creator: IntentCreator

    /// A gate creating its intents through `creator`, whose registry holds `ConfirmIdentityKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// The owner's first-transaction step of a full account (`evidence` `serverMarker`): on a boot-session change, the
    /// gate goes pending, every outbound session is marked retiring, the key counter jumps and the confirmation is
    /// created; a store whose gate was confirmed from local evidence (an upgraded guest) has its gate made pending and the
    /// confirmation ensured even in the same boot session; otherwise nothing is written. A guest (`evidence`
    /// `localEvidence`) makes the same containment writes on a boot-session change and confirms the gate locally in the
    /// same transaction, creating no intent.
    package func onAcquire(
        bootSession: BootSessionID, evidence: GateEvidence, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> GateAcquisition {
        guard case .bound(let binding) = try IdentityBindingStore.binding(in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; the store cannot be acquired"))
        }
        guard binding.bootSession != bootSession else {
            switch (evidence, binding.basis, binding.gate) {
            case (.serverMarker, .localEvidence, _):
                try IdentityBindingStore.makeGatePending(in: &txn)
                let confirmation = try startConfirmation(in: &txn)
                Log.identity.notice("identity gate confirmed from local evidence before an upgrade: pending until the server marker is written")
                return .basisUpgraded(confirmation)
            case (.localEvidence, _, .pending):
                try IdentityBindingStore.confirmGateLocally(in: &txn)
                return .sameBootSession(.confirmed)
            case (.serverMarker, .serverMarker, _), (.localEvidence, _, .confirmed):
                return .sameBootSession(binding.gate)
            }
        }
        try IdentityBindingStore.recordBootSessionChange(bootSession, in: &txn)
        try OutboundMegolmStore.markAllRetiring(in: &txn)
        let counter = try OlmAccountStore.jumpKeyCounterToNextEpoch(in: &txn)
        switch evidence {
        case .serverMarker:
            let confirmation = try startConfirmation(in: &txn)
            Log.identity.notice(
                "boot session changed: identity gate pending, outbound sessions retiring, key counter at \(counter.value, privacy: .public)")
            return .bootSessionChanged(BootSessionChange(keyCounter: counter, confirmation: .intent(confirmation)))
        case .localEvidence:
            try IdentityBindingStore.confirmGateLocally(in: &txn)
            Log.identity.notice(
                "boot session changed: guest's identity gate confirmed locally, outbound sessions retiring, key counter at \(counter.value, privacy: .public)")
            return .bootSessionChanged(BootSessionChange(keyCounter: counter, confirmation: .confirmedLocally))
        }
    }

    /// Whether outbound crypto may run in this boot session, as `source` sees the store.
    package func standing<Source: ReadableTransaction & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> IdentityGateState {
        switch try IdentityBindingStore.binding(in: source) {
        case .bound(let binding): return binding.gate
        case .unbound: throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row"))
        }
    }

    /// Sync delivered `content` as `app.fabric.rollback_markers` (`RollbackMarkerDocument`): when the gate is confirmed
    /// from the server marker and this device's key is missing, another device's write landed on a copy read before
    /// this device's and dropped it (account data has no compare-and-set). The confirmation runs again, without making
    /// the gate pending, so it merges this device's key back onto the latest copy and reads it back; nothing else is
    /// written. Returns the confirmation it started, `nil` when the key is there or the gate is not confirmed from the
    /// server marker (a pending gate's confirmation is already running; a guest has no marker).
    package func syncedMarkers(_ content: JSONObject, in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID? {
        guard case .bound(let binding) = try IdentityBindingStore.binding(in: txn), binding.gate == .confirmed,
            binding.basis == .serverMarker, case .bound(let device) = try IdentityBindingStore.device(in: txn)
        else {
            return nil
        }
        guard case .absent = RollbackMarkerDocument.entry(of: device.rawValue, in: content) else {
            return nil
        }
        let confirmation = try startConfirmation(in: &txn)
        Log.identity.notice("this device's rollback marker is missing from the synced copy; writing it again")
        return confirmation
    }

    /// Creates the confirmation intent unless one is live, and returns the live one.
    package func startConfirmation(in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID {
        let insertion = try creator.insert(
            NewIntent<ConfirmIdentityKind>(
                id: IntentID.random(), payload: .initial, key: ConfirmIdentityPayload.key, source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
        switch insertion {
        case .inserted(let id), .alreadyPresent(let id), .alreadyLive(let id): return id
        }
    }
}

/// What an acquisition's gate step found.
package enum GateAcquisition: Sendable, Equatable {
    /// The store already handled this boot session; the gate is as shown (a guest's pending gate confirmed locally).
    case sameBootSession(IdentityGateState)
    /// The boot session changed and was handled in the transaction.
    case bootSessionChanged(BootSessionChange)
    /// A member owner found the gate confirmed from local evidence (an upgraded guest, EI 1.36): it is pending again and
    /// this `e2ee.confirmIdentity` intent writes the marker.
    case basisUpgraded(IntentID)
}

/// What evidence an owner confirms the identity gate with, chosen from the account's access (EI 1.7, 1.36).
package enum GateEvidence: Sendable, Equatable {
    /// A full account: the server's rollback marker, through `e2ee.confirmIdentity`.
    case serverMarker
    /// A guest: local evidence only, confirmed in the acquisition's transaction.
    case localEvidence
}

/// What the first acquisition of a new boot session did.
package struct BootSessionChange: Sendable, Equatable {
    /// The one-time-key counter after the jump.
    package let keyCounter: KeyCounter
    /// How the gate is confirmed.
    package let confirmation: GateConfirmation
}

/// How a boot-session change's gate is confirmed.
package enum GateConfirmation: Sendable, Equatable {
    /// By this live `e2ee.confirmIdentity` intent.
    case intent(IntentID)
    /// In the same transaction, from local evidence (a guest).
    case confirmedLocally
}
