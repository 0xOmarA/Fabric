package import FabricAccount
package import FabricE2EE
package import FabricStore
internal import FabricWork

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
