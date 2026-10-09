package import FabricAccount
internal import FabricCore
internal import FabricE2EE
package import FabricRuntime
internal import FabricStore
internal import FabricWork
internal import os

/// The app's store step of account creation (`AccountStoreCreating`; EI 1.9, DC 2.6, backbone 3.8), which login's
/// `AccountCreation` runs after it created the sealing item and before the registry row becomes `active`.
///
/// FabricAccount cannot reach DC's schema modules or EI's crypto (backbone G1), so the composition root supplies this
/// step. In order:
///
/// 1. DC creates the store under `store.sqlite.creating` with the store ID the sealing item already names
///    (`AccountStoreFile.create(_:identity:...)`, CR-W12-2) and renames it into place at `awaitingFirstSync`.
/// 2. One fenced transaction writes `identity_binding`: the session's user and device, this Mac's host UUID and boot
///    session, the key check of the new sealing key, this build.
/// 3. EI's custody check matches the sealing item to that binding and publishes the key in memory, which the sealed
///    columns of the next transaction need.
/// 4. One fenced transaction writes the Olm account with its first key upload queued, the session's `credentials`
///    (sealed), and the device bootstrap checklist with every item pending.
///
/// The lease is released at the end, so the runtime acquires the store like any owner once the row is `active`. A
/// failure leaves what was written: the registry row stays at `creating(creatingStore)`, which the next launch
/// completes or undoes (EI 1.7).
///
/// ```swift
/// let creation = AccountCreation(registry: registry, custodian: custodian, stores: AppStoreCreation(environment: environment))
/// let account = try await creation.create(for: session)
/// ```
nonisolated package struct AppStoreCreation: AccountStoreCreating {
    /// The process's environment: paths, custodian, host identity, binding reader, the sender of the first key upload.
    private let environment: RuntimeEnvironment

    /// The step over `environment`.
    package init(environment: RuntimeEnvironment) {
        self.environment = environment
    }

    /// Creates, binds and fills the store of `request.account`.
    package func createStore(_ request: StoreCreationRequest) async throws(StoreCreationFailure) {
        let store = StoreLocation(root: environment.paths, account: request.account)
        let modules: SchemaModuleSet
        do {
            modules = try AccountComposition.accountModules()
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "account modules: \(error)")))
        }
        do throws(StoreFailure) {
            try AccountStoreFile.create(store, identity: request.storeID, modules: modules, creator: .app)
        } catch {
            throw .store(error)
        }
        let binding = try binding(of: request)
        let keys = try keyMaintenance(of: request)
        let writer: FencedWriter
        do {
            let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
            writer = try FencedWriter(
                store: store, lease: lease, registry: .empty, sealing: environment.custodian.sealingKey(for: request.account), feed: ChangeFeed())
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "the new store could not be acquired: \(error)")))
        }
        do throws(StoreFailure) {
            _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                try IdentityBindingRecord.create(binding, in: &txn)
            }
            try await publishKey(of: request.account)
            let own = OwnDevice(user: request.session.userId, device: request.session.deviceId, account: request.account)
            let credentials = request.session.credentials
            _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                _ = try keys.createAccount(for: own, in: &txn)
                try CredentialsRecord.create(credentials, in: &txn)
                try DeviceBootstrap.seed(in: &txn)
            }
        } catch {
            await writer.release()
            Log.launch.error("the new account store could not be filled: \(String(describing: error), privacy: .public)")
            throw .store(error)
        }
        await writer.release()
        Log.launch.notice("the new account store is created and bound")
    }

    /// The binding row of the new store.
    private func binding(of request: StoreCreationRequest) throws(StoreCreationFailure) -> NewIdentityBinding {
        do {
            return NewIdentityBinding(
                storeID: request.storeID, userId: request.session.userId, deviceId: request.session.deviceId,
                hostUUID: try environment.host.hostUUID(), keyCheck: request.sealingKey.keyCheck, bootSession: try environment.host.bootSession(),
                build: BuildIdentity.buildNumber)
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "this Mac's identity: \(error)")))
        }
    }

    /// The key maintenance that creates the Olm account and queues its first upload.
    private func keyMaintenance(of request: StoreCreationRequest) throws(StoreCreationFailure) -> KeyMaintenance {
        let own = OwnDevice(user: request.session.userId, device: request.session.deviceId, account: request.account)
        var kinds = IntentKindRegistry()
        do {
            try kinds.register(UploadKeysKind(device: own, sender: environment.network.sender, custody: CreationCustody()))
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "key upload kind: \(error)")))
        }
        return KeyMaintenance(creator: IntentCreator(kinds: kinds))
    }

    /// EI's custody check of the new store, which publishes its key; anything but `usable` stops the creation.
    private func publishKey(of account: AccountKey) async throws(StoreFailure) {
        let custody = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        let verdict = await custody.check(account, deadline: .userInitiated)
        guard case .usable = verdict else {
            Log.launch.error("the new store's custody check found it unusable: \(String(describing: verdict), privacy: .public)")
            throw .sealingKeyUnavailable(.interactionRequired)
        }
    }

    /// The commit context of the creation transactions.
    private var context: CommitContext {
        let now = environment.time.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// The custody the creation's kind registry names: the creation only queues the first key upload and runs no intent,
/// so nothing waits on it; the owner's runtime runs the upload under the real custody.
nonisolated private struct CreationCustody: OutboundCustody {
    /// Never called during the creation.
    func awaitOutboundAllowed() async {}

    /// Never called during the creation.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}
