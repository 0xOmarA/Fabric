package import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricWork
internal import os

/// The app's store step of account creation (`AccountStoreCreating`; EI 1.9, DC 2.6, backbone 3.8), which login's
/// `AccountCreation` runs after it created the sealing item and before the registry row becomes `active`. It lives in
/// FabricRuntime so that the sign-in composition (`SignInComposition`) builds it the same way in the app and in the test
/// host's `signIn` line.
///
/// FabricAccount cannot reach DC's schema modules or EI's crypto (backbone G1), so the composition root supplies this
/// step. In production's order (EI 1.9 steps 3 to 6):
///
/// 1. DC creates the store under `store.sqlite.creating` with the store ID the sealing item already names
///    (`AccountStoreFile.create(_:identity:...)`, CR-W12-2) and renames it into place at `awaitingFirstSync`
///    (`creation.afterStoreFile`). The store now exists and holds only its schema and metadata.
/// 2. One fenced transaction writes `identity_binding`: the session's user and device, this Mac's host UUID and boot
///    session, the key check of the new sealing key, this build (`creation.afterBinding`).
/// 3. EI's custody check matches the sealing item to that binding and publishes the key in memory, which the sealed
///    columns of the next transaction need; any verdict but `usable` stops the creation here.
/// 4. The creation transaction writes the Olm account with its first key upload queued, the session's `credentials`
///    (sealed, with the token's access), the device bootstrap checklist with every item pending and, for a guest whose
///    name was typed on the guest page, that name as an `edge.profileEdit` intent (`set` of `displayname`), so a kill
///    before the owner runs cannot lose it (`creation.afterCreationTransaction`). It is the creation's one commit point:
///    nothing before it holds a token.
///
/// A guest's binding starts with the identity gate confirmed from local evidence, and its credentials and registry row
/// say `guest` (EI 1.36).
///
/// The lease is released at the end, so the runtime acquires the store like any owner once the row is `active`. A
/// failure leaves what was written, and `AccountCreation` has `CreationRecovery` resolve the row at once from the
/// creation transaction's own `credentials` row; a kill leaves it for the next launch's recovery (EI 1.9).
///
/// ```swift
/// let creation = AccountCreation(stores: AppStoreCreation(environment: environment), recovery: recovery)
/// let account = try await creation.create(for: session)
/// ```
package struct AppStoreCreation: AccountStoreCreating {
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
        try Self.reach("creation.afterStoreFile")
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
        do throws(StoreCreationFailure) {
            try await fill(writer, binding: binding, keys: keys, request: request)
        } catch {
            await writer.release()
            Log.launch.error("the new account store could not be filled: \(String(describing: error), privacy: .public)")
            throw error
        }
        await writer.release()
        Log.launch.notice("the new account store is created and bound")
    }

    /// The binding transaction, the custody check and the creation transaction, with their crash points.
    private func fill(_ writer: FencedWriter, binding: NewIdentityBinding, keys: KeyMaintenance, request: StoreCreationRequest)
        async throws(StoreCreationFailure)
    {
        do throws(StoreFailure) {
            _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                try IdentityBindingRecord.create(binding, in: &txn)
            }
        } catch {
            throw .store(error)
        }
        try Self.reach("creation.afterBinding")
        do throws(StoreFailure) {
            try await publishKey(of: request.account)
            let own = OwnDevice(user: request.grant.userId, device: request.grant.deviceId, account: request.account)
            let credentials = request.grant.credentials
            let name = try await nameEdit(of: request)
            _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                _ = try keys.createAccount(for: own, in: &txn)
                try CredentialsRecord.create(credentials, in: &txn)
                try DeviceBootstrap.seed(in: &txn)
                try name?.queue(in: &txn)
            }
        } catch {
            throw .store(error)
        }
        try Self.reach("creation.afterCreationTransaction")
    }

    /// The binding row of the new store.
    private func binding(of request: StoreCreationRequest) throws(StoreCreationFailure) -> NewIdentityBinding {
        do {
            let gate: InitialGate =
                switch request.grant.access {
                case .member: .pendingServerMarker
                case .guest, .unknown: .confirmedFromLocalEvidence
                }
            return NewIdentityBinding(
                storeID: request.storeID, userId: request.grant.userId, deviceId: request.grant.deviceId,
                hostUUID: try environment.host.hostUUID(), keyCheck: request.sealingKey.keyCheck, bootSession: try environment.host.bootSession(),
                build: BuildIdentity.buildNumber, gate: gate)
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "this Mac's identity: \(error)")))
        }
    }

    /// The key maintenance that creates the Olm account and queues its first upload.
    private func keyMaintenance(of request: StoreCreationRequest) throws(StoreCreationFailure) -> KeyMaintenance {
        let own = OwnDevice(user: request.grant.userId, device: request.grant.deviceId, account: request.account)
        var kinds = IntentKindRegistry()
        do {
            try kinds.register(UploadKeysKind(device: own, sender: environment.network.sender, custody: CreationCustody()))
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "key upload kind: \(error)")))
        }
        return KeyMaintenance(creator: IntentCreator(kinds: kinds))
    }

    /// The typed guest name's intent, created through a creator that registers `AccountOperationKind<ProfileEditOperation>`
    /// (the kind the owner registers too, so it runs there); `nil` for every grant without a typed name, and for a guest
    /// whose server manages `displayname` (owner decision 15, EI 1.36): the account-management policy is read with the
    /// guest's new token before the store holds any facts, and only a field the server manages queues nothing. A policy
    /// that could not be read queues the edit, whose send step asks the owner's policy again before any request.
    private func nameEdit(of request: StoreCreationRequest) async throws(StoreFailure) -> GuestNameIntent? {
        guard case .guest(let session, .typed(let name)) = request.grant else {
            return nil
        }
        let operation = GuestNameEdit.operation(name)
        let permissions = ServerAccountPermissions(
            stored: NoRecordedServerFacts(), sender: environment.network.sender,
            scope: .provisional(ProvisionalCredential(homeserver: session.homeserver, token: session.tokens.access)))
        if case .withheld(let refusal) = operation.permission(under: await permissions.policy(trace: TraceID.random())) {
            Log.launch.notice("the guest's typed name is not queued: the server manages it (\(String(describing: refusal), privacy: .public))")
            return nil
        }
        let context = OperationContext(
            sender: environment.network.sender, account: request.account, user: request.grant.userId, homeserver: request.grant.homeserver,
            facts: NoRecordedServerFacts())
        var kinds = IntentKindRegistry()
        do {
            try kinds.register(AccountOperationKind<ProfileEditOperation>(context: context))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "profile edit kind: \(error)"))
        }
        return GuestNameIntent(creator: IntentCreator(kinds: kinds), operation: operation)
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

    /// Reaches the store step's crash point `name`; an armed `fail` rule fails the creation there with an injected
    /// store failure.
    private static func reach(_ name: String) throws(StoreCreationFailure) {
        if CrashPoint(name).reach() == .fail {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected at \(name)")))
        }
    }
}

/// The guest's typed name, queued in the creation transaction as its first `edge.profileEdit` intent (EI 1.36).
private struct GuestNameIntent {
    /// The creator whose registry holds the profile edit kind.
    let creator: IntentCreator
    /// `set` of `displayname`.
    let operation: ProfileEditOperation

    /// Inserts the intent in the creation transaction.
    func queue(in txn: inout WriteTransaction) throws(StoreFailure) {
        let kind = ProfileEditOperation.kindID
        _ = try creator.insert(
            NewIntent<AccountOperationKind<ProfileEditOperation>>(
                id: IntentID.random(), payload: AccountOperationPayload(operation), key: IdempotencyKey(kind: kind, naturalText: "guest name"),
                source: .internalWork, dependencies: [], trace: TraceID.random()),
            in: &txn)
    }
}

/// The custody the creation's kind registry names: the creation only queues the first key upload and runs no intent,
/// so nothing waits on it; the owner's runtime runs the upload under the real custody.
private struct CreationCustody: OutboundCustody {
    /// Never called during the creation.
    func awaitOutboundAllowed() async {}

    /// Never called during the creation.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}
