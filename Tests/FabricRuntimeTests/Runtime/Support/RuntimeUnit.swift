import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricStringsBase
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// One app process's environment over a scratch data root, for the ownership tests (PN 1.3.2, EI 1.7, 1.11): the
/// real registry, stores, custody and runtime, over a Keychain double whose updates can be held, a homeserver that
/// never answers, and a presenter that counts. `signIn()` leaves an account as login does: a store bound to its
/// sealing-key item, an Olm account, a sealed access token and an `active` registry row. Its store is cloned from the
/// process's template (`StoreTemplates`, docs/TESTING.md 2) rather than created, and every clock of the unit is the
/// manual source the test passes, so no Keychain or teardown deadline passes unless the test advances past it.
final class RuntimeUnit: Sendable {
    /// The data root.
    let paths: FabricPaths
    /// The Keychain.
    let keychain: GatedKeychain
    /// The Keychain namespace of the run.
    let namespace: KeychainNamespace
    /// The custodian.
    let custodian: KeyCustodian
    /// The registry, opened as the app.
    let registry: AccountRegistry
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// The other processes' side of the signals.
    let platform: RecordedSignals
    /// The homeserver.
    let server: SilentHomeserver
    /// The presenter.
    let presenter: CountingPresenter
    /// The environment every runtime of the unit is built from.
    let environment: RuntimeEnvironment

    /// A unit for a process of `role`, whose environment presents through `presenting`, whose runtime, custodian and
    /// permission monitor run on `time` (awake time on its suspending clock, backoff and deadlines on its continuous
    /// one, tracked tasks in its activity; a fresh manual source nothing advances unless the test passes its own), hears
    /// the operating system's events from `systemEvents` (none unless a test passes its own),
    /// holds `activity` around its batches and passes, tells `safetyPasses` of each safety pass, registers `fixtureMigration`,
    /// reads its account set as `accountSet` says, posts and hears its process signals as `signals` says (its registry
    /// posts through them too), and whose
    /// homeserver answers the server facts reads as `serverFacts` says and a guest's upgrade as `upgrade` says; requests
    /// go to `sender` instead when one is given, and uploads and downloads to `transfers`. Its data root and Keychain are new unless `root` and `keychain` name the
    /// ones an earlier process of the same Mac left. The custodian's Keychain deadlines and the authorization monitor run
    /// on the runtime's two clocks: manual clocks nothing advances make every Keychain answer beat its deadline. Every
    /// owner's sync engine, intent engine and loop supervisor draw their backoff jitter from `syncJitter` (`random`, as
    /// in production, unless a test advances by exact backoffs), and so does the ownership coordinator's retry. The
    /// app's launch reports its creation recovery to `creationRecoveries`. Its custody checks read store bindings
    /// through `bindings` (the production reader unless a test makes reads fail; `signIn()` always reads the store).
    static func make(
        role: RuntimeRole = .app, presenting: UnitPresenter = .counting, time: TimeSource = ManualTimeSource().timeSource,
        activity: any ActivityAssertions = NoActivityAssertions(),
        safetyPasses: any SafetyPassObserver = NoSafetyPassObserver(), fixtureMigration: (any DataMigration)? = nil,
        accountSet: UnitAccountSet = .registry, serverFacts: SilentFacts = .silent, upgrade: SilentUpgrade = .silent,
        sender: (any RequestSender)? = nil, transfers: (any TransferSender)? = nil, root: UnitRoot = .fresh, keychain sharedKeychain: UnitKeychain = .fresh,
        syncJitter: SyncJitter = .random, creationRecoveries: any CreationRecoveryObserver = NoCreationRecoveryObserver(),
        host: any HostIdentitySource = FixedHost(), signals unitSignals: UnitSignals = .loopback,
        bindings: any BindingSource = StoreBindingReader(profile: .host), systemEvents: any SystemEvents = NoSystemEvents(),
        grantPresence: any AgentGrantPresence = NoAgentGrants(), search: SearchEngineChoice = .blindIndex,
        historyFetch: HistoryFetchChoice = .suiteDefault
    ) async throws -> RuntimeUnit {
        let paths: FabricPaths =
            switch root {
            case .fresh: FabricPaths(root: try TestScratch.newFolder(named: "runtime"))
            case .at(let folder): FabricPaths(root: folder)
            }
        let keychain: GatedKeychain
        let namespace: KeychainNamespace
        switch sharedKeychain {
        case .fresh:
            keychain = GatedKeychain()
            namespace = KeychainNamespace.testRun("w91-\(UUID().uuidString.prefix(8))")
        case .shared(let given, let givenNamespace):
            keychain = given
            namespace = givenNamespace
        }
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: time)
        let platform = RecordedSignals()
        let signals: any ProcessSignals =
            switch unitSignals {
            case .loopback: LoopbackSignals(platform: platform)
            case .loopbackOver(let other): LoopbackSignals(platform: other)
            case .given(let given): given
            }
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let server = SilentHomeserver(role: role, facts: serverFacts, upgrade: upgrade, time: time)
        let presenter = CountingPresenter()
        let environmentPresenter: any NotificationPresenter =
            switch presenting {
            case .counting: presenter
            case .given(let given): given
            }
        let board = HealthBoard()
        let reading: AccountSetReading =
            switch accountSet {
            case .registry: .fromRegistry
            case .faulted(let faults): .through(faults.source(over: registry))
            case .firstRead(let firstRead): .through(firstRead.source(over: registry))
            case .rowRead(let rowRead): .through(rowRead.source(over: registry))
            }
        let attention = AttentionSource(idle: RecentInput(), time: time)
        let environment = RuntimeEnvironment(
            role: role, paths: paths, network: RuntimeNetwork(sender: sender ?? server, transfers: transfers ?? server, bytes: server, control: server),
            registry: registry, credentials: CredentialStore(registry: registry), custodian: custodian, host: host,
            bindings: bindings, signals: signals, systemEvents: systemEvents, presenter: environmentPresenter,
            authorization: AuthorizationMonitor(presenter: environmentPresenter, role: .interface, presence: RecentInput(), time: time, sink: board),
            board: board, attention: attention, time: time, build: BuildStamp(bytes: [9, 1]),
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])),
            vocabulary: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"),
            temporary: TemporaryPlaintextRoot(url: try TestScratch.newFolder(named: "plaintext")),
            deliveredList: .shared, probe: NoHolderProbe(), resources: ResourceCensus(activity: time.activity), activity: activity,
            safetyPasses: safetyPasses, fixtureMigration: fixtureMigration,
            accountSet: reading, creationRecoveries: creationRecoveries, syncJitter: syncJitter, grantPresence: grantPresence,
            search: search == .searchFile ? SearchFileConfiguration(mentions: SearchMentions.self, now: { time.mac.now().milliseconds }) : nil, historyFetch: historyFetch)
        return RuntimeUnit(
            paths: paths, keychain: keychain, namespace: namespace, custodian: custodian, registry: registry,
            logouts: try await PendingServerLogouts.open(paths, profile: .host), platform: platform, server: server, presenter: presenter,
            environment: environment)
    }

    /// A unit of its parts.
    private init(
        paths: FabricPaths, keychain: GatedKeychain, namespace: KeychainNamespace, custodian: KeyCustodian, registry: AccountRegistry,
        logouts: PendingServerLogouts, platform: RecordedSignals, server: SilentHomeserver, presenter: CountingPresenter,
        environment: RuntimeEnvironment
    ) {
        self.paths = paths
        self.keychain = keychain
        self.namespace = namespace
        self.custodian = custodian
        self.registry = registry
        self.logouts = logouts
        self.platform = platform
        self.server = server
        self.presenter = presenter
        self.environment = environment
    }

    /// The environment of another process of `role` on the unit's data root: the same Keychain, registry, stores and
    /// server, with a custodian and a health board of its own, so no custody check of the unit's process has
    /// published an account's sealing key there. Its requests reach the server as the process of `role`
    /// (`ProcessSender`), so the server's sync record tells the two processes apart. Its signals are the unit's unless
    /// `signals` cuts them off: then neither process hears the other's, as with an owner frozen by `SIGSTOP`, which
    /// handles no `yieldRequested` (PN 1.3.3). A `held` link keeps its posts from both processes until the test
    /// releases the hold, so the test chooses the moment the unit's process hears them.
    func otherProcess(role: RuntimeRole, signals link: UnitSignalLink = .shared) -> RuntimeEnvironment {
        let base = environment
        let board = HealthBoard()
        let signals: any ProcessSignals =
            switch link {
            case .shared: base.signals
            case .cutOff: LoopbackSignals(platform: RecordedSignals())
            case .held(let hold): HeldSignals(base: base.signals, hold: hold)
            }
        let network = RuntimeNetwork(
            sender: ProcessSender(server: server, role: role), transfers: base.network.transfers, bytes: base.network.bytes,
            control: base.network.control)
        return RuntimeEnvironment(
            role: role, paths: base.paths, network: network, registry: base.registry, credentials: CredentialStore(registry: base.registry),
            custodian: KeyCustodian(backend: keychain, namespace: namespace, time: base.time), host: base.host, bindings: base.bindings,
            signals: signals, systemEvents: base.systemEvents, presenter: base.presenter,
            authorization: AuthorizationMonitor(presenter: base.presenter, role: .interface, presence: RecentInput(), time: base.time, sink: board),
            board: board, attention: base.attention, time: base.time, build: base.build, renderer: base.renderer, vocabulary: base.vocabulary,
            temporary: base.temporary, deliveredList: base.deliveredList, probe: base.probe,
            resources: base.resources)
    }

    /// A process runtime over the unit's environment that uses `agent.sqlite` as `agentStatus` says (not at all unless a
    /// test runs the agent's health notices or account reports).
    func processRuntime(agentStatus: AgentStatusAccess = .none) throws -> ProcessRuntime {
        try ProcessRuntime(environment: environment, agentStatus: agentStatus, logouts: logouts)
    }

    /// A process runtime over the unit's environment whose requests go to `spareServer`, a homeserver of its own, so a
    /// test that holds two runtimes of one process (`ProcessAccess`'s never-run stand-in and an episode) can tell
    /// which one's sender it was given. Everything else is the unit's.
    func spareRuntime(spareServer: SilentHomeserver) throws -> ProcessRuntime {
        let base = environment
        let network = RuntimeNetwork(sender: spareServer, transfers: spareServer, bytes: spareServer, control: spareServer)
        let spare = RuntimeEnvironment(
            role: base.role, paths: base.paths, network: network, registry: base.registry, credentials: base.credentials, custodian: base.custodian,
            host: base.host, bindings: base.bindings, signals: base.signals, systemEvents: base.systemEvents, presenter: base.presenter,
            authorization: base.authorization, board: base.board, attention: base.attention, time: base.time, build: base.build, renderer: base.renderer,
            vocabulary: base.vocabulary, temporary: base.temporary, deliveredList: base.deliveredList, probe: base.probe, resources: base.resources,
            activity: base.activity, safetyPasses: base.safetyPasses, fixtureMigration: base.fixtureMigration, accountSet: base.accountSet)
        return try ProcessRuntime(environment: spare, agentStatus: .none, logouts: logouts)
    }

    /// A homeserver of its own for a spare runtime, on the unit's clocks.
    func spareServer() -> SilentHomeserver {
        SilentHomeserver(role: environment.role, facts: .silent, upgrade: .silent, time: environment.time)
    }

    /// A signed-in account as login leaves it, with the registry row's `access` (a member's unless a test says otherwise)
    /// and the refresh token `refresh` the login issued (none unless a test says otherwise), under the key `key` (a new
    /// one unless a test names it), its row written through `registry` (the unit's own unless a test passes another
    /// process's, whose `accountsChanged` posts go through that process's signals).
    func signIn(
        access: AccountAccess = .member, refresh: RefreshTokenGrant = .notIssued, key: AccountKey? = nil, through registry: AccountRegistry? = nil
    ) async throws -> RegisteredAccount {
        let registry = registry ?? self.registry
        let account = try key ?? Self.newAccountKey()
        let user = try UserId("@alice:fabric.test")
        let device = try DeviceId("RUNTIMEDEV")
        let store = StoreLocation(root: paths, account: account)
        let modules = try AccountComposition.accountModules()
        let storeID = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let key = (0..<32).map { UInt8(($0 * 7 + 3) % 256) }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + key + Array(repeating: 0, count: 8))
        let host = FixedHost()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: user, deviceId: device, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        let own = OwnDevice(user: user, device: device, account: account)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: UnreachableServer(), custody: OpenCustody()))
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        let tokens = IssuedTokens(access: AccessToken("unit-token"), refresh: refresh, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        guard case .usable = await custody.check(account, deadline: .launch) else {
            await writer.release()
            throw RuntimeUnitError.custody
        }
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
            try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
        }
        await writer.release()
        let homeserver = try HomeserverURL(validating: "https://silent.invalid")
        let row = try await registry.create(
            NewRegistration(key: account, userId: user, deviceId: device, homeserver: homeserver, access: access, replaces: .original, signIn: access == .guest ? .withoutPassword : .password))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw RuntimeUnitError.registry
        }
        return active
    }

    /// A new account key, as a sign-in draws it.
    static func newAccountKey() throws -> AccountKey {
        try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
    }

    /// Advances the store's custody watermark past what the sealing-key item records, as a key generation whose
    /// mirror write never landed leaves it; the store must not be owned.
    func advanceStoreWatermark(_ account: AccountKey) async throws {
        let store = StoreLocation(root: paths, account: account)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let count = try KeyIdCount(1)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            _ = try OlmAccountStore.reserveKeyIds(count, in: &txn)
        }
        await writer.release()
    }

    /// Starts the data migration `job` with `total` items in `account`'s store, as the schema step that names it does
    /// (DC 2.6); the store must not be owned.
    func startMigration(_ job: DataMigrationJobID, total: Int64, of account: AccountKey) async throws {
        let store = StoreLocation(root: paths, account: account)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try txn.startMigrationJob(job, total: total)
        }
        await writer.release()
    }

    /// Moves `account` from `active` to `loggingOut(.stoppingOwners)`, as the journal's first step does.
    func beginLogout(_ account: AccountKey) async throws {
        guard case .found(let row) = try await registry.account(account),
            case .applied = try await registry.transition(account, from: row.sequence, to: .loggingOut(.stoppingOwners))
        else {
            throw RuntimeUnitError.registry
        }
    }

    /// Returns once `account`'s registry stage is `stage`.
    func waitForStage(_ account: AccountKey, _ stage: AccountStage) async throws {
        let changes = environment.signals.incoming()
        if case .found(let row) = try await registry.account(account), row.stage == stage {
            return
        }
        for await signal in changes where signal == .accountsChanged {
            if case .found(let row) = try await registry.account(account), row.stage == stage {
                return
            }
        }
    }

    /// Whether `account`'s store directory exists.
    func storeExists(_ account: AccountKey) -> Bool {
        FileManager.default.fileExists(atPath: StoreLocation(root: paths, account: account).paths.directory.path(percentEncoded: false))
    }

    /// Whether `account`'s `owner.lock` is free now, probed by taking it at once as another process would.
    func lockIsFree(_ account: AccountKey) async throws -> Bool {
        let store = StoreLocation(root: paths, account: account)
        let acquirer = FileLeaseAcquirer(modules: try AccountComposition.accountModules())
        do throws(OwnershipFailure) {
            LeaseHolder(try await acquirer.acquire(store, as: .host, wait: .immediate)).release()
            return true
        } catch {
            guard case .heldBy = error else {
                throw error
            }
            return false
        }
    }

    /// Takes `account`'s lock as another process (a test host) would and keeps it until the holder is released.
    func holdLockElsewhere(_ account: AccountKey) async throws -> LeaseHolder {
        let store = StoreLocation(root: paths, account: account)
        return LeaseHolder(try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .host, wait: .immediate))
    }

    /// Rewrites the custody watermark the sealing-key item of `account` records (its last eight bytes, big-endian) to
    /// `watermark`, as a later owner's mirror write leaves it once the store was restored from an older copy: the
    /// Keychain is then ahead of the store, which the next custody check retires as rolled back (EI 1.6, 1.7).
    func setMirroredWatermark(of account: AccountKey, to watermark: UInt64) {
        let item = namespace.sealingKeyItem(account)
        let bytes = keychain.value(of: item) ?? []
        let field = (0..<8).map { UInt8(truncatingIfNeeded: watermark >> (8 * (7 - UInt64($0)))) }
        keychain.place(item, bytes: Array(bytes.dropLast(8)) + field)
    }

    /// The custody watermark the sealing-key item records (its last eight bytes, big-endian).
    func mirroredWatermark(of account: AccountKey) -> UInt64 {
        let bytes = keychain.value(of: namespace.sealingKeyItem(account)) ?? []
        return bytes.suffix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The commit context of the unit's own writes.
    static var context: CommitContext {
        let now = ManualClock().continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// Which presenter a unit's environment uses.
enum UnitPresenter: Sendable {
    /// The unit's `CountingPresenter`.
    case counting
    /// This one; the unit's `CountingPresenter` then sees nothing.
    case given(any NotificationPresenter)
}

/// Whether another process of a unit hears the unit's process signals.
enum UnitSignalLink: Sendable {
    /// Both processes post and hear the same signals, as two processes of one Mac do.
    case shared
    /// The other process has signals of its own: neither hears the other's (an owner frozen by `SIGSTOP`).
    case cutOff
    /// The other process hears the unit's posts at once, and its own posts reach both processes only once the test
    /// releases `hold`, in the order they were made: a notification the center has not delivered yet. A test reads what
    /// the other process did before the unit's process heard its `yieldRequested`.
    case held(SignalHold)
}

/// Where a unit's process runtime reads its account set.
enum UnitAccountSet: Sendable {
    /// The unit's registry, as every composition root reads it.
    case registry
    /// The registry behind these faults.
    case faulted(AccountSetFaults)
    /// The registry, with this action run inside the first read.
    case firstRead(AccountSetFirstRead)
    /// The registry, with this action run inside the first read of one account's row.
    case rowRead(AccountRowReadAction)
}

/// The process signals of a unit's process.
enum UnitSignals: Sendable {
    /// A `LoopbackSignals` over the unit's `RecordedSignals`, as every composition root wraps its platform.
    case loopback
    /// A `LoopbackSignals` over this platform, the other processes' side.
    case loopbackOver(any ProcessSignals)
    /// These signals in place of a loopback.
    case given(any ProcessSignals)
}

/// Why a unit could not be set up.
enum RuntimeUnitError: Error {
    /// A registry transition was refused.
    case registry
    /// The new store's custody check did not find it usable.
    case custody
}

/// Where a unit's data root is.
enum UnitRoot: Sendable {
    /// A new folder of the test's scratch scope.
    case fresh
    /// This existing folder, such as a power-cut image of an earlier process's root.
    case at(URL)
}

/// The Keychain a unit's process sees.
enum UnitKeychain: Sendable {
    /// A new, empty Keychain double under a namespace of its own.
    case fresh
    /// This Keychain double under this namespace, which an earlier process of the same Mac wrote.
    case shared(GatedKeychain, KeychainNamespace)
}
