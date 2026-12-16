internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricCrypto
internal import FabricE2EE
internal import FabricRuntime
internal import FabricStore
internal import FabricWork

/// Signs a device in as login leaves it (EI 1.8, 1.9; C29: key before database), for the `provision` control line: the
/// system tests register a user and its device at tuwunel, and a host makes it an account of the root.
///
/// In order: a new account store (`AccountStoreFile.create`, which picks the store ID); the sealing item naming that
/// store, written to the shared keychain; one fenced transaction writing `identity_binding` (this Mac, this boot
/// session, the key check); one writing the Olm account with its first key upload queued, the sealed credentials and
/// the sharing policy the line chose (EI 1.18);
/// then the registry row through `creating(creatingStore)` to `active`, whose `accountsChanged` makes every host of the
/// root start the account's ownership. Sign-in is the app's (EI 1.9), so the row is written through a registry handle
/// opened as the app's writer whatever the host's role. Production login (`AccountCreation`) picks the store ID before the store
/// exists, which `AccountStoreFile.create` cannot take yet, so the host keeps the order the integration scenarios use.
///
/// ```swift
/// let account = try await HostProvisioner(environment: environment).provision(request)
/// ```
struct HostProvisioner: Sendable {
    /// The host's environment.
    let environment: HostEnvironment

    /// Creates the account of `request` and returns its key once the registry shows it `active`. The creation is
    /// registered as running in this process (`LiveCreations`), so this host's own creation recovery never touches it;
    /// the store is written before its row, so another app host's recovery that meets the row finds the credentials and
    /// finishes it, which the registration accepts.
    func provision(_ request: ProvisionRequest) async throws(ControlFailure) -> AccountKey {
        let account = try Self.newAccountKey()
        return try await environment.runtime.creations.whileCreating(account) { () async throws(ControlFailure) -> AccountKey in
            try await create(account, request: request)
        }
    }

    /// The store, the item, the creation transactions and the registry row of `account`.
    private func create(_ account: AccountKey, request: ProvisionRequest) async throws(ControlFailure) -> AccountKey {
        let store = StoreLocation(root: environment.paths, account: account)
        let modules: SchemaModuleSet
        do {
            modules = try AccountComposition.accountModules()
        } catch {
            throw .hostFailure("account modules: \(error)")
        }
        let storeID: StoreID
        do {
            storeID = try AccountStoreFile.create(
                store, modules: modules, creator: .host, process: environment.runtime.process, census: environment.runtime.resources)
        } catch {
            throw .hostFailure("store creation: \(error)")
        }
        var generator = SystemRandomNumberGenerator()
        let key = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let item = SecretBytes([1] + storeID.bytes + key + Array(repeating: 0, count: 8))
        guard environment.keychain.place(environment.namespace.sealingKeyItem(account), value: item) == .success else {
            throw .hostFailure("the sealing item could not be written")
        }
        let check = HMACSHA256.tag(key: SecretBytes(key), message: Array("fabric.sealing.check".utf8) + storeID.bytes)
        try await writeStore(store: store, modules: modules, storeID: storeID, check: check, request: request)
        try await register(account, request: request)
        return account
    }

    /// The store's creation transactions: the binding, then the Olm account and the credentials.
    private func writeStore(store: StoreLocation, modules: SchemaModuleSet, storeID: StoreID, check: [UInt8], request: ProvisionRequest)
        async throws(ControlFailure)
    {
        let host = environment.runtime.host
        let own = OwnDevice(user: request.user, device: request.device, account: store.account)
        let binding: NewIdentityBinding
        let keys: KeyMaintenance
        do {
            binding = NewIdentityBinding(
                storeID: storeID, userId: request.user, deviceId: request.device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
                bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
            var kinds = IntentKindRegistry()
            try kinds.register(UploadKeysKind(device: own, sender: environment.coordinator, custody: ProvisioningCustody()))
            keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        } catch {
            throw .hostFailure("binding: \(error)")
        }
        let writer: FencedWriter
        do {
            let lease = try await FileLeaseAcquirer(modules: modules, process: environment.runtime.process, census: environment.runtime.resources)
                .acquire(store, as: .host, wait: .immediate)
            writer = try FencedWriter(
                store: store, lease: lease, profile: ConnectionProfile.host.making(environment.runtime.role.storeSyncs), registry: .empty,
                sealing: environment.custodian.sealingKey(for: store.account),
                feed: ChangeFeed(census: environment.runtime.resources), census: environment.runtime.resources)
        } catch {
            throw .hostFailure("lease: \(error)")
        }
        do throws(StoreFailure) {
            _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                try IdentityBindingRecord.create(binding, in: &txn)
            }
            guard await custodyFindsUsable(store.account) else {
                await writer.release()
                throw StoreFailure.sealingKeyUnavailable(.interactionRequired)
            }
            _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
                _ = try keys.createAccount(for: own, in: &txn)
                try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: request.tokens), in: &txn)
                if case .chosen(let policy) = request.policy {
                    try SharingPolicyStore.setAccount(policy, in: &txn)
                }
            }
        } catch {
            await writer.release()
            throw .hostFailure("creation transaction: \(error)")
        }
        await writer.release()
    }

    /// EI's custody check of the new store: it matches the sealing item to the binding just written and publishes the
    /// key in memory, which the sealed creation transaction needs.
    private func custodyFindsUsable(_ account: AccountKey) async -> Bool {
        let runtime = environment.runtime
        let custody = StoreCustody(custodian: runtime.custodian, host: runtime.host, bindings: runtime.bindings, root: runtime.paths)
        guard case .usable = await custody.check(account, deadline: .background) else {
            return false
        }
        return true
    }

    /// The registry row, moved to `active`.
    private func register(_ account: AccountKey, request: ProvisionRequest) async throws(ControlFailure) {
        let applied: Bool
        do throws(RegistryFailure) {
            let registry = try await AccountRegistry.open(
                environment.paths, writer: .app, profile: ConnectionProfile.host.making(environment.runtime.role.storeSyncs),
                signals: environment.signals)
            let row = try await registry.create(
                NewRegistration(key: account, userId: request.user, deviceId: request.device, homeserver: request.homeserver))
            switch try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)) {
            case .applied(let creating):
                switch try await registry.transition(account, from: creating.sequence, to: .active) {
                case .applied: applied = true
                case .lostRace(let current): applied = current.stage == .active
                }
            case .lostRace(let current):
                applied = current.stage == .active
            }
        } catch {
            throw .hostFailure("registry: \(error)")
        }
        guard applied else {
            throw .hostFailure("the registry row lost a race")
        }
    }

    /// A fresh account key: 32 lower-case hex digits.
    private static func newAccountKey() throws(ControlFailure) -> AccountKey {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        do {
            return try AccountKey(Hexadecimal.encode(bytes))
        } catch {
            throw .hostFailure("account key: \(error)")
        }
    }

    /// The commit context of the creation transactions, on the host's continuous clock (CR-W6-4).
    private var context: CommitContext {
        let now = environment.time.source.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// The device a `provision` line signs in.
struct ProvisionRequest: Sendable {
    /// The user.
    let user: UserId
    /// The device the server created at registration.
    let device: DeviceId
    /// The tokens the login answer issued.
    let tokens: IssuedTokens
    /// The homeserver the registry row names.
    let homeserver: HomeserverURL
    /// The account's sharing policy.
    let policy: ProvisionedSharingPolicy
}

/// The sharing policy a `provision` line gives the account (EI 1.18).
enum ProvisionedSharingPolicy: Sendable, Equatable {
    /// No choice is stored: `SharingPolicy.accountDefault` applies, as for an account the user never changed.
    case accountDefault
    /// The account chose this policy.
    case chosen(SharingPolicy)

    /// The policy the line's `sharingPolicy` member names: `default` for the account default, a `SharingPolicy` name
    /// for that choice, and no member for `crossSignedOrIdentityless`, the choice the system suites' nio peers need
    /// (they never cross-sign; owner decision 15). Any other name is refused.
    init(member: String?) throws(ControlFailure) {
        switch member {
        case .none:
            self = .chosen(.crossSignedOrIdentityless)
        case "default":
            self = .accountDefault
        case .some(let name):
            do {
                self = .chosen(try SharingPolicy(name: name))
            } catch {
                throw .badRequest("provision has an unknown sharingPolicy: \(name)")
            }
        }
    }
}

/// The custody the creation transaction's kind registry names: the creation only queues the first key upload and runs
/// no intent, so nothing ever waits on it; the owner's runtime runs the upload under the real custody.
private struct ProvisioningCustody: OutboundCustody {
    /// Never called during provisioning.
    func awaitOutboundAllowed() async {}

    /// Never called during provisioning.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}
