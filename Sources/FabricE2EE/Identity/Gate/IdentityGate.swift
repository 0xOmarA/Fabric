internal import FabricCore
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
/// ```swift
/// let gate = IdentityGate(creator: creator)
/// let acquisition = try gate.onAcquire(bootSession: current, in: &txn)
/// ```
package struct IdentityGate: Sendable {
    /// Creates the confirmation intent.
    private let creator: IntentCreator

    /// A gate creating its intents through `creator`, whose registry holds `ConfirmIdentityKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// The owner's first-transaction step: on a boot-session change, the gate goes pending, every outbound
    /// session is marked retiring, the key counter jumps and the confirmation is created; otherwise nothing is
    /// written.
    package func onAcquire(bootSession: BootSessionID, in txn: inout WriteTransaction) throws(StoreFailure) -> GateAcquisition {
        guard case .bound(let binding) = try IdentityBindingStore.binding(in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; the store cannot be acquired"))
        }
        guard binding.bootSession != bootSession else {
            return .sameBootSession(binding.gate)
        }
        try IdentityBindingStore.recordBootSessionChange(bootSession, in: &txn)
        try OutboundMegolmStore.markAllRetiring(in: &txn)
        let counter = try OlmAccountStore.jumpKeyCounterToNextEpoch(in: &txn)
        let confirmation = try startConfirmation(in: &txn)
        Log.identity.notice(
            "boot session changed: identity gate pending, outbound sessions retiring, key counter at \(counter.value, privacy: .public)")
        return .bootSessionChanged(BootSessionChange(keyCounter: counter, confirmation: confirmation))
    }

    /// Whether outbound crypto may run in this boot session, as `source` sees the store.
    package func standing<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> IdentityGateState {
        switch try IdentityBindingStore.binding(in: source) {
        case .bound(let binding): return binding.gate
        case .unbound: throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row"))
        }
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
    /// The store already handled this boot session; nothing was written, and the gate is as it was.
    case sameBootSession(IdentityGateState)
    /// The boot session changed and was handled in the transaction.
    case bootSessionChanged(BootSessionChange)
}

/// What the first acquisition of a new boot session did.
package struct BootSessionChange: Sendable, Equatable {
    /// The one-time-key counter after the jump.
    package let keyCounter: KeyCounter
    /// The live `e2ee.confirmIdentity` intent.
    package let confirmation: IntentID
}
