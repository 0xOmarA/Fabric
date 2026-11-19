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
/// The server is a tenant of the test process's shared native-OIDC server of the token policy (`ScenarioServer`), or one
/// of the fixture's own when the account signs in on tuwunel's OAuth pages (`ServerUse.nativeOAuthSignIn`).
/// Tokens never expire on tuwunel's own clock while a test runs: a test makes the server reject a token through the
/// proxy (`expire(_:)`), which answers it as tuwunel answers a token past its lifetime, and the refresh that follows
/// reaches tuwunel, which rotates the pair for real.
///
/// Two test clocks: `clocks` drives the coordinator (deadlines, the stable-path hold, network epochs) and
/// `ownerClocks` the owner's refresher, its homeserver-clock estimate and the store's commit instants, so a test can let
/// the Mac "sleep" for the owner without timing out requests, and the other way round. The custodian's custody deadlines
/// run on clocks of their own that nothing moves, so a custody check never times out and never parks a sleeper on the
/// owner's clocks, where a test counts the refresher's.
///
/// The coordinator reads its tokens through a forwarding source (`RejectionCountingCredentials`) that counts each token
/// rejection it reports (`rejections`), so a test waits for the server's 401 to reach the coordinator as an event.
final class SessionFixture: Sendable {
    /// The server.
    let server: ScenarioServer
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
    /// The token rejections the coordinator has reported to `credentials`: one per 401 that names the account's token.
    let rejections: CountWaiters
    /// Network observations for the coordinator.
    private let network: NetworkFeed
    /// The current owner.
    private let current: Mutex<SessionOwner?>

    /// Runs `body` against a tenant of the shared native-OIDC server whose tokens follow `tokens`, signed in by
    /// `signIn`, its items in a `keychain` double, and tears everything down afterwards. `tokens` should outlast the
    /// test: a lifetime a test can cross in real time makes its outcome depend on the machine's speed, and a test
    /// makes a token expire with `expire(_:)` instead.
    ///
    /// `serverTime` says where the `Date` of the answers comes from: as tuwunel served it, or from the listener's
    /// virtual clock from before the sign-in on (`SessionServerTime.virtual`), for a test that moves the owner's clock
    /// and the proxy's together so the token issue instants the refresher reads move with it.
    static func with<Result: Sendable>(
        tokens: TokenPolicy, keychain: SessionKeychain = .readOnly, signIn: SessionSignIn = .oauth,
        serverTime: SessionServerTime = .asServed, body: @Sendable (SessionFixture) async throws -> Result
    ) async throws -> Result {
        let use: ServerUse =
            switch signIn {
            case .oauth: .nativeOAuthSignIn
            case .password, .loginToken, .registration: .tenant
            }
        let configuration = ServerConfiguration(listening: .reserved, oauth: .native, tokens: tokens)
        return try await ScenarioServer.with(configuration, proxyClock: serverTime.proxyClock, use: use) { server, proxy in
            if case .virtual = serverTime {
                try await proxy.setServerTime(age: .asServed, date: .fromVirtualClock)
            }
            let alice = try await server.registerUser(prefix: "alice")
            let network = NetworkFeed()
            let fixture = try await SessionFixture.make(
                server: server, proxy: proxy, alice: alice, keychain: keychain, signIn: signIn, network: network)
            let follow = fixture.clocks.activity.root("session.follow") { await fixture.coordinator.follow(network.observations) }
            let outcome: Swift.Result<Result, any Error>
            do {
                outcome = .success(try await fixture.run(body))
            } catch {
                outcome = .failure(error)
            }
            network.finish()
            await follow.value
            return try outcome.get()
        }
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

    /// A marked whoami read, with its number in the query so the proxy can distinguish attempts by caller.
    func whoami(number: Int) async -> Result<GetTokenOwnerResponse, NetworkFailure> {
        await netOutcome { () throws(NetworkFailure) in
            try await coordinator.send(NumberedWhoami(number: number), scope: scope, options: SendOptions(trace: .random())).value
        }
    }

    /// The stored `credentials` row, read through the current owner's writer.
    func row() async throws -> CredentialsSnapshot {
        let lookup = try await owner.writer.write(.commandImport(TraceID.random()), context: Self.context(ownerClocks)) {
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

    /// Makes the server reject `token` from now on as tuwunel rejects an access token past its lifetime: the proxy
    /// answers every request carrying it with 401 `M_UNKNOWN_TOKEN`, `soft_logout: true`, while tuwunel still holds it,
    /// so the refresh that answer calls for reaches tuwunel and rotates the pair. No test waits for a lifetime.
    func expire(_ token: AccessToken) async throws {
        try await proxy.expireAccessToken(token.revealForAuthorizationHeader(), logout: .soft)
    }

    /// Makes the refresh token's lifetime end as tuwunel's does on its token endpoint: the next refresh grant is
    /// answered `invalid_grant` without reaching tuwunel, after which the account is soft logged out (the access
    /// token's rejection said so) and a re-authentication reaches tuwunel again.
    func expireRefreshGrant() async throws {
        _ = try await proxy.addRule(
            .exactPath("/_tuwunel/oidc/token", method: .post),
            .replace(ReplacementResponse(status: 400, body: .json(["error": "invalid_grant"])), forward: .never), times: 1)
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

    /// Sends `observation` to the coordinator and returns once it applied it.
    func observe(_ observation: NetworkObservation) async {
        await network.apply(observation)
    }

    /// Returns once the coordinator has reported at least `count` token rejections (`rejections`), a pending wait of the
    /// test with no deadline.
    func untilRejected(atLeast count: Int) async {
        _ = await PendingWaits.shared.awaiting("the coordinator reports \(count) token rejection(s)") { await rejections.wait(atLeast: count) }
    }

    /// While the refresh holds the authentication slot, a read cannot move from its queue to a rejection.
    func untilReadsWaitForRefresh(_ count: Int) async throws {
        try await PendingWaits.shared.awaiting("the coordinator reports \(count) rejected or authentication-queued reads") {
            let queueChanges = coordinator.slotQueueChanges
            while !Task.isCancelled {
                let mark = queueChanges.generation
                let rejected = rejections.count
                let queued = coordinator.queuedRequests(in: scope, rateClass: .authentication)
                if rejected + queued >= count {
                    return
                }
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await queueChanges.wait(since: mark) }
                    group.addTask { await self.rejections.wait(atLeast: rejected + 1) }
                    _ = await group.next()
                    group.cancelAll()
                }
            }
            throw CancellationError()
        }
    }

    /// Moves the coordinator's clocks forward by `duration` in steps of `step`, each returning once what its timers
    /// woke has settled (`ManualTimeSource.advance`), so a debounce that comes due advances the epoch before the next.
    func advanceCoordinator(by duration: Duration, step: Duration) async {
        await clocks.settle()
        var moved = Duration.zero
        while moved < duration {
            let next = min(step, duration - moved)
            await clocks.advance(by: next)
            moved += next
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
        server: ScenarioServer, proxy: FaultProxy, alice: TestAccount, keychain kind: SessionKeychain, signIn: SessionSignIn,
        network: NetworkFeed
    ) async throws -> SessionFixture {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "session"))
        let account = try AccountKey("a43a43a43a43a43a43a43a43a43a43a4")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: QuietSignals())
        let credentials = CredentialStore(registry: registry)
        let rejections = CountWaiters()
        let clocks = TestTimeSource()
        let ownerClocks = TestTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: RejectionCountingCredentials(base: credentials, rejections: rejections),
                transport: RoutingTransport(routes: [server.serverURL: proxy.url]), time: clocks.timeSource, spill: .memoryOnly))
        let localpart = String(alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let browser = await TestBrowser(username: localpart, password: alice.password)
        let flows = SignInFlows(
            sender: coordinator, authenticator: browser, channel: .tests, estimate: ServerClockEstimate(time: ownerClocks.timeSource),
            time: ownerClocks.timeSource)
        guard case .ready(let profile) = await flows.discover(.url(homeserver)), case .oauth(let metadata, _) = profile.auth else {
            throw SessionSetupError.noOAuth
        }
        let session: SignedInSession
        do {
            session = try await signIn.session(flows: flows, metadata: metadata, homeserver: homeserver, server: server, alice: alice)
        } catch {
            throw SessionSetupError.signInFailed(String(describing: error), browser: await browser.failures)
        }
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self])
        let keychain: any PlacingKeychain =
            switch kind {
            case .readOnly: LockableKeychain()
            case .writable: MemoryKeychain()
            }
        let namespace = KeychainNamespace.testRun("w43-session")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: TestTimeSource().timeSource)
        try await bind(
            store, modules: modules, session: session, account: account, keychain: keychain, namespace: namespace,
            custodian: custodian, root: paths, context: context(ownerClocks))
        try await register(account, session: session, in: registry)
        let fixture = SessionFixture(
            server: server, proxy: proxy, alice: alice, clocks: clocks, ownerClocks: ownerClocks, coordinator: coordinator,
            homeserver: homeserver, metadata: metadata, browser: browser, flows: flows, session: session, account: account,
            store: store, modules: modules, custodian: custodian,
            readers: try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: custodian.sealingKey(for: account)),
            registry: registry, credentials: credentials, rejections: rejections, network: network)
        try await fixture.changeOwner()
        return fixture
    }

    /// Creates the store, binds it to a sealing key in `keychain`, checks custody (which publishes the key) and
    /// writes the session's `credentials` row in the creation transaction's form.
    private static func bind(
        _ store: StoreLocation, modules: SchemaModuleSet, session: SignedInSession, account: AccountKey,
        keychain: any PlacingKeychain, namespace: KeychainNamespace, custodian: KeyCustodian, root: FabricPaths,
        context: CommitContext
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

    /// The commit context of the fixture's writes, at the owner clocks' instant.
    static func context(_ clocks: TestTimeSource) -> CommitContext {
        let now = clocks.timeSource.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// A fixture of its parts.
    private init(
        server: ScenarioServer, proxy: FaultProxy, alice: TestAccount, clocks: TestTimeSource, ownerClocks: TestTimeSource,
        coordinator: RequestCoordinator, homeserver: HomeserverURL, metadata: AuthServerMetadata, browser: TestBrowser,
        flows: SignInFlows, session: SignedInSession, account: AccountKey, store: StoreLocation, modules: SchemaModuleSet,
        custodian: KeyCustodian, readers: ReaderPool, registry: AccountRegistry, credentials: CredentialStore, rejections: CountWaiters,
        network: NetworkFeed
    ) {
        self.server = server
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
        self.rejections = rejections
        self.network = network
        current = Mutex(nil)
    }
}

/// Where the `Date` of a session fixture's answers comes from (`SessionFixture.with(serverTime:)`).
enum SessionServerTime: Sendable, Equatable {
    /// As tuwunel served it: the machine's wall clock.
    case asServed
    /// The listener's virtual clock, which only the test moves (`FaultProxy.advanceClock(by:)`).
    case virtual

    /// The clock of the fixture's proxy listener.
    var proxyClock: ProxyClock {
        switch self {
        case .asServed: .real
        case .virtual: .virtual
        }
    }
}

/// The coordinator's credential source in a session fixture: forwards every call to the credential store and counts
/// each token rejection before forwarding it, so a test waits for the rejection (`SessionFixture.rejections`) instead of
/// polling the proxy log for the 401.
struct RejectionCountingCredentials: CredentialSource {
    /// The store every call goes to.
    let base: CredentialStore
    /// Where rejections are counted.
    let rejections: CountWaiters

    /// The store's credentials.
    func current(for account: AccountKey) async -> CredentialRead {
        await base.current(for: account)
    }

    /// The store's credentials for a request: the owner refreshes a token past its lifetime first.
    func usable(for account: AccountKey) async -> CredentialRead {
        await base.usable(for: account)
    }

    /// Counts the rejection, then lets the store answer it.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        rejections.increment()
        return await base.tokenRejected(rejection)
    }

    /// Tells the store that a resent request was accepted.
    func resentTokenAccepted(_ account: AccountKey, generation: CredentialGeneration) async {
        await base.resentTokenAccepted(account, generation: generation)
    }

    /// The store's generation changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        base.generationChanges(account)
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
    /// The sign-in failed with this error; `browser` holds why each of the test browser's real flows failed.
    case signInFailed(String, browser: [String])
    /// The custody check did not find the store usable.
    case custody
    /// The registry did not reach `active`.
    case registry
    /// No owner exists.
    case noOwner
    /// The store holds no credentials.
    case noCredentials
}

/// The real whoami endpoint with a distinct query value for each logical read.
private struct NumberedWhoami: Endpoint {
    /// The underlying spec operation.
    static let operation = GetTokenOwner.operation
    /// The read method.
    static let method = GetTokenOwner.method
    /// The normal token requirement.
    static let auth = GetTokenOwner.auth
    /// The read's effect.
    static let effect = GetTokenOwner.effect
    /// The same authentication slot used by the refresh.
    static let rateClass = GetTokenOwner.rateClass
    /// The logical read number, carried by every attempt.
    let number: Int
    /// The real whoami path.
    var location: EndpointLocation { GetTokenOwner().location }
    /// A number the proxy records and tuwunel ignores.
    var query: [QueryItem] { [QueryItem(name: "test_read", value: String(number))] }
    /// The read has no body.
    var body: RequestBody { .none }
    /// The read's normal deadlines.
    var timeout: TimeoutProfile { GetTokenOwner().timeout }

    /// Decodes the real whoami response.
    static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> GetTokenOwnerResponse {
        try GetTokenOwner.decode(response)
    }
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
