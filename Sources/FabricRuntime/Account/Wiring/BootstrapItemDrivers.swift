package import FabricAccount
internal import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork
internal import os

/// The `identityGateConfirmed` item of the device bootstrap checklist (EI 1.12; W7.4 request): done once the
/// identity gate is confirmed in this boot session (`IdentityGate.standing(in:)`), driven by the one live
/// `e2ee.confirmIdentity` intent (`startConfirmation(in:)`, which finds a live one before creating another). It also
/// covers a new store, created with the gate pending.
package struct IdentityGateDriver: BootstrapItemDriver {
    /// The gate.
    private let gate: IdentityGate

    /// A driver over `gate`.
    package init(gate: IdentityGate) {
        self.gate = gate
    }

    /// `identityGateConfirmed`.
    package var item: BootstrapItem { .identityGateConfirmed }

    /// Met when the gate is confirmed.
    package func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        switch try gate.standing(in: txn) {
        case .confirmed: .met
        case .pending: .unmet
        }
    }

    /// The live confirmation, or a new one.
    package func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        .intent(try gate.startConfirmation(in: &txn))
    }
}

/// The `deviceKeysPublished` item (EI 1.12): done once the device keys are published, driven by the one live
/// `e2ee.uploadKeys` intent.
package struct DeviceKeysDriver: BootstrapItemDriver {
    /// Key maintenance over the complete registry.
    private let keys: KeyMaintenance

    /// A driver over `keys`.
    package init(keys: KeyMaintenance) {
        self.keys = keys
    }

    /// `deviceKeysPublished`.
    package var item: BootstrapItem { .deviceKeysPublished }

    /// Met when `olm_account.device_keys_state` is `published`.
    package func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        guard case .found(let account) = try OlmAccountStore.account(in: txn), case .published = account.deviceKeysState else {
            return .unmet
        }
        return .met
    }

    /// The live upload, or a new one.
    package func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        switch try keys.requestUpload(.replenish(.asNeeded), in: &txn) {
        case .inserted(let id), .alreadyLive(let id), .alreadyPresent(let id): .intent(id)
        }
    }
}

/// The `crossSigningReady` item (EI 1.12, 1.28): done once this device is verified by the own identity, driven by
/// the silent `e2ee.identityOperation(.bootstrapCrossSigning)` when the own `/keys/query` shows that no master key
/// is published. While an identity exists that has not verified this device, the verification prompt is the user's
/// to answer (`awaitingUser`); a deferral is recorded as `declined` by the prompt. Before the own keys were ever
/// queried nothing can be decided, and nothing is started: `CrossSigningReadinessLoop` evaluates the item again
/// once the own keys arrive. The bootstrap is ordered after `deviceKeysPublished`: while this device's keys are not
/// published nothing is started either (its device signature would be refused by a server that holds no keys for
/// the device), and the loop evaluates the item again once the key upload's record commits. Once a bootstrap of this
/// store succeeded, a reading of "no master key" is an own query older than its publication, so the driver names that
/// bootstrap instead of starting a second one over the identity it published; the next own query reads the identity
/// back and marks the item done.
package struct CrossSigningDriver: BootstrapItemDriver {
    /// This device.
    private let own: OwnDevice
    /// Starts the identity operation.
    private let operations: IdentityOperations
    /// The bootstrap's keys, generated before the transaction.
    private let material: BootstrapMaterial

    /// A driver for `own`'s account, starting `material` through `operations`.
    package init(own: OwnDevice, operations: IdentityOperations, material: BootstrapMaterial) {
        self.own = own
        self.operations = operations
        self.material = material
    }

    /// `crossSigningReady`.
    package var item: BootstrapItem { .crossSigningReady }

    /// Met when this device is verified by the own identity (a finished bootstrap leaves it so once the own keys are
    /// read back).
    package func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        switch try OwnCrossSigning.standing(of: own, in: txn) {
        case .verified: .met
        case .unknown, .noIdentity, .needsUser: .unmet
        }
    }

    /// The bootstrap when no identity is published, none succeeded here and this device's keys are published; otherwise
    /// nothing runs until the user, the own keys or the key upload moves.
    package func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        guard case .noIdentity = try OwnCrossSigning.standing(of: own, in: txn) else {
            return .awaitingUser
        }
        if case .succeeded(let published) = try IdentityOperations.succeededBootstrap(in: txn) {
            Log.identity.notice("the own keys read no master key after this store's bootstrap succeeded; waiting for the next own query")
            return .intent(published)
        }
        guard case .published = try OwnDeviceKeys.standing(in: txn) else {
            Log.identity.info("the cross-signing bootstrap waits until this device's keys are published")
            return .awaitingUser
        }
        switch material {
        case .prepared(let prepared):
            return .intent(try operations.start(prepared, in: &txn))
        case .unavailable(let failure):
            Log.identity.error("the cross-signing bootstrap could not generate its keys: \(String(describing: failure), privacy: .public)")
            return .awaitingUser
        }
    }
}

/// The keys of a silent bootstrap, generated outside the transaction that may start it (EI 1.28 step 1).
package enum BootstrapMaterial: Sendable {
    /// The prepared operation.
    case prepared(PreparedIdentityOperation)
    /// The keys could not be generated.
    case unavailable(OperationPreparationError)

    /// Fresh keys for one evaluation; unused keys are dropped with the value and never stored.
    package static func generate() -> BootstrapMaterial {
        do {
            return .prepared(try PreparedIdentityOperation.bootstrapCrossSigning())
        } catch {
            return .unavailable(error)
        }
    }
}

/// The `heldVerificationsSigned` item (EI 1.12; PLAN W12.5): done once every `verified` pin of another user carries a
/// valid signature of the account's current user-signing key, or its refusal is recorded (`HeldVerifications`). It is
/// evaluated only once `crossSigningReady` is done or declined; while this device does not hold the current
/// user-signing key it waits (`awaitingUser`, with no prompt of its own: the key arrives with this device's verification
/// or the recovery key, which `crossSigningReady`'s prompt already asks for). Its work is one `e2ee.uploadSignatures`
/// with a held-pin payload per unsigned pin; the checklist records the first. `CrossSigningReadinessLoop` re-checks it
/// after every trust commit even when it is done.
package struct HeldVerificationsDriver: BootstrapItemDriver {
    /// This device.
    private let own: OwnDevice
    /// Starts the uploads.
    private let signing: HeldVerifications

    /// A driver for `own`'s account, creating its uploads through `creator`, whose registry holds `UploadSignaturesKind`.
    package init(own: OwnDevice, creator: IntentCreator) {
        self.own = own
        signing = HeldVerifications(own: own, creator: creator)
    }

    /// `heldVerificationsSigned`.
    package var item: BootstrapItem { .heldVerificationsSigned }

    /// Met when `crossSigningReady` is settled and every verified pin is signed or refused.
    package func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        guard try Self.crossSigningSettled(in: txn), case .signed = try HeldVerifications.standing(of: own, in: txn) else {
            return .unmet
        }
        return .met
    }

    /// One upload per unsigned pin; nothing while `crossSigningReady` is open or the user-signing key is not held.
    package func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        guard try Self.crossSigningSettled(in: txn) else {
            return .awaitingUser
        }
        switch try HeldVerifications.standing(of: own, in: txn) {
        case .signed, .keyNotHeld:
            return .awaitingUser
        case .unsigned(let pins):
            return try signing.startSigning(pins, in: &txn).map(BootstrapStart.intent) ?? .awaitingUser
        }
    }

    /// Whether `crossSigningReady` is done or declined in `txn`.
    static func crossSigningSettled(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let row = try DeviceBootstrap.rows(in: txn).first(where: { $0.item == .crossSigningReady }) else {
            return false
        }
        switch row.state {
        case .done, .declined: return true
        case .pending: return false
        }
    }
}
