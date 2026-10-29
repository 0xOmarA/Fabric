import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// An account signed in with OAuth on tuwunel's native OIDC server and wired the way the runtime wires an owner
/// (EI 1.9, 1.10): the real coordinator (URLSession transport, every request routed through the fault proxy),
/// a bound account store whose `credentials` row the sign-in wrote, an `active` registry row, the
/// `CredentialStore` attached with the owner's `TokenRefresher`, and the owner can change.
///
/// Two test clocks: `clocks` drives the coordinator (deadlines, the stable-path hold, network epochs) and
/// `ownerClocks` the owner's refresher and its homeserver-clock estimate, so a test can let the Mac "sleep"
/// for the owner without timing out requests, and the other way round.
final class SessionFixture: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy every request of Fabric goes through.
    let proxy: FaultProxy
    /// The user, registered on the server with a password.
    let alice: TestAccount
    /// The coordinator's clocks.
    let clocks: TestTimeSource
    /// The owner's clocks.
    let ownerClocks: TestTimeSource
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// The homeserver as Fabric knows it: the proxy.
    let homeserver: HomeserverURL
    /// The authorisation server metadata discovery found.
    let metadata: AuthServerMetadata
    /// The browser the sign-in used.
    let browser: TestBrowser
    /// The sign-in executor.
    let flows: SignInFlows
    /// What the sign-in produced.
    let session: SignedInSession
    /// The account.
    let account: AccountKey
    /// The account store.
    let store: StoreLocation
    /// The store's modules.
    let modules: SchemaModuleSet
    /// The custodian holding the store's sealing key.
    let custodian: KeyCustodian
    /// Readers of the store.
    let readers: ReaderPool
    /// The registry.
    let registry: AccountRegistry
    /// The credential store the coordinator reads tokens from.
    let credentials: CredentialStore
    /// Network observations for the coordinator.
    private let network: AsyncStream<NetworkObservation>.Continuation
    /// The current owner.
    private let current: Mutex<SessionOwner?>

    /// Runs `body` against a fresh server with `tokens`, signed in by `signIn`, its items in a `keychain` double,
    /// and tears everything down afterwards.
    static func with<Result: Sendable>(
        tokens: TokenPolicy, suite: String, keychain: SessionKeychain = .readOnly, signIn: SessionSignIn = .oauth,
        body: @Sendable (SessionFixture) async throws -> Result
    ) async throws -> Result {
        let instance = try await TuwunelInstance.start(
            InstanceVariant(suite: suite, listening: .reserved, oauth: .native, tokens: tokens))
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL)
            alice = try await instance.registerUser(prefix: "alice")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            let outcome: Swift.Result<Result, any Error>
            do {
                let fixture = try await SessionFixture.make(
                    instance: instance, proxy: proxy, alice: alice, keychain: keychain, signIn: signIn, network: network)
                group.addTask { await fixture.coordinator.follow(observations) }
                outcome = .success(try await fixture.run(body))
            } catch {
                outcome = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return outcome
        }
        await proxy.stop()
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// The current owner.
    var owner: SessionOwner {
        get throws {
            guard let owner = current.withLock({ $0 }) else {
                throw SessionSetupError.noOwner
            }
            return owner
        }
    }

    /// The account's scope.
    var scope: RequestScope { .account(account) }

    /// Ends the current owner as a kill would (the writer closes, nothing else runs), then makes a new owner
    /// with a fresh estimate that has seen no `Date`: a new writer (the next fencing generation), a refresher
    /// started over the store and attached as the credential store's owner route.
    @discardableResult
    func changeOwner() async throws -> SessionOwner {
        if let previous = current.withLock({ $0 }) {
            await previous.writer.release()
        }
        let owner = try await makeOwner()
        current.withLock { $0 = owner }
        await credentials.attach(account, readers: readers, route: .owner(owner.refresher))
        return owner
    }

    /// `GET /account/whoami` through the coordinator with the account's token.
    func whoami() async -> Result<GetTokenOwnerResponse, NetworkFailure> {
        await netOutcome { () throws(NetworkFailure) in
            try await coordinator.read(GetTokenOwner(), scope: scope, options: ReadOptions(base: SendOptions(trace: .random()))).value
        }
    }

    /// The stored `credentials` row, read through the current owner's writer.
    func row() async throws -> CredentialsSnapshot {
        let lookup = try await owner.writer.write(.commandImport(TraceID.random()), context: Self.context) {
            txn throws(StoreFailure) -> CredentialsLookup in
            try CredentialsRecord.read(in: txn)
        }.value
        guard case .found(let row) = lookup else {
            throw SessionSetupError.noCredentials
        }
        return row
    }

    /// The account's registry stage.
    func stage() async throws -> AccountStage {
        guard case .found(let row) = try await registry.account(account) else {
            throw SessionSetupError.registry
        }
        return row.stage
    }

    /// Waits until the server rejects `token` (its lifetime ran out on the server's clock).
    func waitUntilRejected(_ token: AccessToken) async throws {
        let http = HarnessHTTP(baseURL: instance.baseURL)
        try await eventually("the server rejects the token", timeout: .seconds(30), interval: .milliseconds(100)) {
            try await http.send(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: token.revealForAuthorizationHeader()
            ).status == 401
        }
    }

    /// A token of another device of the user, issued now with the same lifetime as Fabric's: once the server
    /// rejects it, every token Fabric holds that was issued earlier has expired too, and Fabric's own tokens were
    /// never used after expiry, so the server's first, soft answer for them is still Fabric's to see (tuwunel
    /// answers an expired token softly once, then forgets it).
    func expiryWitness() async throws -> AccessToken {
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let response = try await HarnessHTTP(baseURL: instance.baseURL).send(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(localpart)],
                    "password": .string(alice.password), "refresh_token": true,
                ])
        ).requiring(status: 200..<300, path: "login")
        return AccessToken(try response.document().root.decode(String.self, at: "access_token"))
    }

    /// The token endpoint requests carrying the refresh grant the proxy has logged since `since`, once it has
    /// finished each of them, so their statuses are final.
    func refreshes(since: Int = 0) async throws -> [ProxyLogEntry] {
        try await proxy.finishedLog(since: since) { $0.method == "POST" && $0.path.hasPrefix("/_tuwunel/oidc/token") }
    }

    /// The proxy log's current length, a mark for `refreshes(since:)`.
    func logMark() async throws -> Int {
        try await proxy.log().count
    }

    /// Sends `observation` to the coordinator and waits until it applied it.
    func observe(_ observation: NetworkObservation) async throws {
        let before = await coordinator.networkFollowProgress.observationsApplied
        network.yield(observation)
        try await eventually("the coordinator applies \(observation)") {
            await coordinator.networkFollowProgress.observationsApplied > before
        }
    }

    /// Moves the coordinator's clocks forward in steps, letting woken work run between them.
    func advanceCoordinator(by duration: Duration, step: Duration) async throws {
        var moved = Duration.zero
        while moved < duration {
            let next = min(step, duration - moved)
            await clocks.advance(by: next)
            moved += next
            for _ in 0..<50 {
                await Task.yield()
            }
            try await eventually("the due epoch debounce fires") {
                await coordinator.networkFollowProgress.debounce != .due
            }
        }
    }

    /// Runs `body` and releases the owner's writer afterwards.
    private func run<Result: Sendable>(_ body: @Sendable (SessionFixture) async throws -> Result) async throws -> Result {
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await body(self))
        } catch {
            result = .failure(error)
        }
        if let owner = current.withLock({ $0 }) {
            await owner.writer.release()
        }
        return try result.get()
    }

    /// A writer, an estimate and a refresher over the store.
    private func makeOwner() async throws -> SessionOwner {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(
            store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let estimate = ServerClockEstimate(time: ownerClocks.timeSource)
        let refresher = try await TokenRefresher.start(
            writer: writer, account: account, registry: registry, sender: coordinator, estimate: estimate,
            time: ownerClocks.timeSource)
        return SessionOwner(writer: writer, refresher: refresher, estimate: estimate)
    }

    /// Signs in and builds the account around the session.
    private static func make(
        instance: TuwunelInstance, proxy: FaultProxy, alice: TestAccount, keychain kind: SessionKeychain, signIn: SessionSignIn,
        network: AsyncStream<NetworkObservation>.Continuation
    ) async throws -> SessionFixture {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "session"))
        let account = try AccountKey("a43a43a43a43a43a43a43a43a43a43a4")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: QuietSignals())
        let credentials = CredentialStore(registry: registry)
        let clocks = TestTimeSource()
        let ownerClocks = TestTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver), credentials: credentials,
                transport: RoutingTransport(routes: [instance.baseURL: proxy.url]), time: clocks.timeSource, spill: .memoryOnly))
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let browser = await TestBrowser(username: localpart, password: alice.password)
        let flows = SignInFlows(
            sender: coordinator, authenticator: browser, channel: .release, estimate: ServerClockEstimate(time: ownerClocks.timeSource),
            time: ownerClocks.timeSource)
        guard case .ready(let profile) = await flows.discover(.url(homeserver)), case .oauth(let metadata, _) = profile.auth else {
            throw SessionSetupError.noOAuth
        }
        let session = try await signIn.session(flows: flows, metadata: metadata, homeserver: homeserver, instance: instance, alice: alice)
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self])
        let keychain: any PlacingKeychain =
            switch kind {
            case .readOnly: LockableKeychain()
            case .writable: MemoryKeychain()
            }
        let namespace = KeychainNamespace.testRun("w43-session")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: .system)
        try await bind(
            store, modules: modules, session: session, account: account, keychain: keychain, namespace: namespace,
            custodian: custodian, root: paths)
        try await register(account, session: session, in: registry)
        let fixture = SessionFixture(
            instance: instance, proxy: proxy, alice: alice, clocks: clocks, ownerClocks: ownerClocks, coordinator: coordinator,
            homeserver: homeserver, metadata: metadata, browser: browser, flows: flows, session: session, account: account,
            store: store, modules: modules, custodian: custodian,
            readers: try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: custodian.sealingKey(for: account)),
            registry: registry, credentials: credentials, network: network)
        try await fixture.changeOwner()
        return fixture
    }

    /// Creates the store, binds it to a sealing key in `keychain`, checks custody (which publishes the key) and
    /// writes the session's `credentials` row in the creation transaction's form.
    private static func bind(
        _ store: StoreLocation, modules: SchemaModuleSet, session: SignedInSession, account: AccountKey,
        keychain: any PlacingKeychain, namespace: KeychainNamespace, custodian: KeyCustodian, root: FabricPaths
    ) async throws {
        let storeID = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keyBytes = (0..<32).map { UInt8(($0 * 13 + 7) % 256) }
        let host = SessionHost()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let keyCheck = Array(
            HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: keyBytes)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: session.userId, deviceId: session.deviceId, hostUUID: try host.hostUUID(),
            keyCheck: try KeyCheck(bytes: keyCheck), bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + keyBytes + Array(repeating: 0, count: 8))
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: root)
        guard case .usable = await custody.check(account, deadline: .launch) else {
            await writer.release()
            throw SessionSetupError.custody
        }
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try CredentialsRecord.create(session.credentials, in: &txn)
        }
        await writer.release()
    }

    /// Registers `account` and moves it to `active`, as account creation does.
    private static func register(_ account: AccountKey, session: SignedInSession, in registry: AccountRegistry) async throws {
        let row = try await registry.create(
            NewRegistration(key: account, userId: session.userId, deviceId: session.deviceId, homeserver: session.homeserver))
        guard case .applied(let storing) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: storing.sequence, to: .active)
        else {
            throw SessionSetupError.registry
        }
    }

    /// The commit context of the fixture's writes.
    static var context: CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// A fixture of its parts.
    private init(
        instance: TuwunelInstance, proxy: FaultProxy, alice: TestAccount, clocks: TestTimeSource, ownerClocks: TestTimeSource,
        coordinator: RequestCoordinator, homeserver: HomeserverURL, metadata: AuthServerMetadata, browser: TestBrowser,
        flows: SignInFlows, session: SignedInSession, account: AccountKey, store: StoreLocation, modules: SchemaModuleSet,
        custodian: KeyCustodian, readers: ReaderPool, registry: AccountRegistry, credentials: CredentialStore,
        network: AsyncStream<NetworkObservation>.Continuation
    ) {
        self.instance = instance
        self.proxy = proxy
        self.alice = alice
        self.clocks = clocks
        self.ownerClocks = ownerClocks
        self.coordinator = coordinator
        self.homeserver = homeserver
        self.metadata = metadata
        self.browser = browser
        self.flows = flows
        self.session = session
        self.account = account
        self.store = store
        self.modules = modules
        self.custodian = custodian
        self.readers = readers
        self.registry = registry
        self.credentials = credentials
        self.network = network
        current = Mutex(nil)
    }
}

/// Which keychain double holds a session fixture's items.
enum SessionKeychain: Sendable {
    /// `LockableKeychain`: reads only, every write refused; the credential tests never write an item, so a write
    /// would be a defect they catch.
    case readOnly
    /// `MemoryKeychain`: the system's add, update, read and delete semantics, for the logout journal, which saves
    /// and deletes its pending-logout item and deletes the sealing key.
    case writable
}

/// A keychain double a fixture can seed with an item as login left it.
protocol PlacingKeychain: KeychainBackend {
    /// Writes `item` with `bytes` without going through the custodian.
    func place(_ item: KeychainItemName, bytes: [UInt8])
}

extension LockableKeychain: PlacingKeychain {}

extension MemoryKeychain: PlacingKeychain {}

/// One owner of the fixture's account.
struct SessionOwner: Sendable {
    /// Its writer.
    let writer: FencedWriter
    /// Its refresher.
    let refresher: TokenRefresher
    /// Its estimate of the homeserver clock.
    let estimate: ServerClockEstimate
}

/// A fixture step that did not reach the state the tests start from.
enum SessionSetupError: Error {
    /// Discovery found no OAuth server.
    case noOAuth
    /// The custody check did not find the store usable.
    case custody
    /// The registry did not reach `active`.
    case registry
    /// No owner exists.
    case noOwner
    /// The store holds no credentials.
    case noCredentials
}

/// This Mac, with fixed answers.
private struct SessionHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x55, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x66, count: 16))
    }
}

/// A process-signal sink that drops what is posted.
private struct QuietSignals: ProcessSignals {
    /// Drops `signal`.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// No incoming signals.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        .ended()
    }
}
