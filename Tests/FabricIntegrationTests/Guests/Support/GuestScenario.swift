import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricUI
import FabricWork
import Foundation

/// tuwunel of a guest variant behind the fault proxy, the real coordinator, and one app process's runtime environment
/// over a scratch data root (EI 1.36, PN 1.3.7): the starting point of the guest integration tests. A guest is signed in
/// through the production sign-in composition (`SignInComposition`, the one the window's `SignInSurface` and the test
/// host's `signIn` line build), so the account is created exactly as the app creates it, and the runtime under test is
/// the production `ProcessRuntime`.
final class GuestScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy Fabric's requests go through.
    let proxy: FaultProxy
    /// The coordinator.
    let coordinator: RequestCoordinator
    /// The homeserver as Fabric knows it: the proxy.
    let homeserver: HomeserverURL
    /// The data root.
    let paths: FabricPaths
    /// The Keychain double.
    let keychain: MemoryKeychain
    /// The custodian.
    let custodian: KeyCustodian
    /// The registry.
    let registry: AccountRegistry
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// The runtime's environment.
    let environment: RuntimeEnvironment

    /// Runs `body` against a fresh server of `variant`, a proxy whose `guest_strict` rule is on and whose `/sync` long
    /// polls end as `longPolls` says, and an environment whose Mac is `host`, and tears everything down.
    static func with<Result: Sendable>(
        _ variant: InstanceVariant, host: any HostIdentitySource = LogoutHost(), longPolls: GuestLongPolls = .server,
        _ body: @Sendable (GuestScenario) async throws -> Result
    ) async throws -> Result {
        let instance = try await TuwunelInstance.start(variant)
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: longPolls.clock, longPoll: longPolls.mode)
            try await proxy.enableGuestStrict()
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let result: Swift.Result<Result, any Error>
        do {
            let scenario = try await GuestScenario.make(instance: instance, proxy: proxy, host: host)
            result = .success(try await body(scenario))
        } catch {
            result = .failure(error)
        }
        await proxy.stop()
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// Continues as a guest named `name` through the production sign-in sheet; returns how the sheet ended and the
    /// options it offered. No deadline (docs/TESTING.md 2, "Waiting"): each step waits on the sheet's own state change,
    /// which the answer to its request brings, and the wait is registered (`PendingWaits`), so a hang names it.
    func continueAsGuest(name: String) async throws -> GuestSignIn {
        await PendingWaits.shared.awaiting("the guest sign-in sheet to settle") { await self.continueAsGuestOnTheSheet(name: name) }
    }

    /// Continues as a guest named `name` through the production sign-in sheet with no deadline (docs/TESTING.md 2,
    /// "Waiting"): each step waits on the sheet's own state change, which the answer to its request brings.
    @MainActor
    func continueAsGuestOnTheSheet(name: String) async -> GuestSignIn {
        await guestOnMain(name: name)
    }

    /// Signs in `user` with its password through the production sign-in sheet (a member sign-in, perhaps of a stored
    /// guest's user), with no deadline: the wait is registered (`PendingWaits`), so a hang names it.
    func signIn(user: String, password: String) async throws -> SignInState {
        await PendingWaits.shared.awaiting("the password sign-in sheet to settle") { await self.signInOnTheSheet(user: user, password: password) }
    }

    /// Signs in `user` with its password through the production sign-in sheet with no deadline (docs/TESTING.md 2,
    /// "Waiting"): each step waits on the sheet's own state change, which the answer to its request brings, so the
    /// runner's watchdog is the only hang guard and a loaded machine cannot fail the step.
    @MainActor
    func signInOnTheSheet(user: String, password: String) async -> SignInState {
        await passwordOnMain(user: user, password: password)
    }

    /// The runtime of `account` once `runtime` owns it, looked up again at every ownership change the coordinator
    /// publishes (it publishes `owning` after the runtime is in place), never on a clock; fails when the changes end
    /// before the account is owned.
    func acquired(_ account: AccountKey, in runtime: ProcessRuntime) async throws -> AccountRuntime {
        let changes = runtime.coordinator.stateChanges()
        if let owned = await runtime.coordinator.runtime(of: account) {
            return owned
        }
        for await _ in changes {
            if let owned = await runtime.coordinator.runtime(of: account) {
                return owned
            }
        }
        throw GuestScenarioError.notAcquired(account)
    }

    /// The guest sign-in on the main actor, where the sheet's model lives.
    @MainActor
    private func guestOnMain(name: String) async -> GuestSignIn {
        let signIn = composition()
        signIn.model.submitServer(homeserver.baseText)
        let methods = await Self.settled(signIn.model)
        signIn.model.continueAsGuest(name: name)
        let end = await Self.settled(signIn.model)
        return GuestSignIn(methods: methods, end: end)
    }

    /// The password sign-in on the main actor.
    @MainActor
    private func passwordOnMain(user: String, password: String) async -> SignInState {
        let signIn = composition()
        signIn.model.submitServer(homeserver.baseText)
        _ = await Self.settled(signIn.model)
        signIn.model.signIn(user: user, password: password)
        return await Self.settled(signIn.model)
    }

    /// A process runtime over the environment.
    func processRuntime() throws -> ProcessRuntime {
        try ProcessRuntime(environment: environment, agentStatus: .none, logouts: logouts)
    }

    /// The runtime of `account` once `runtime` owns it, looked up at every ownership change (`acquired(_:in:)`), with
    /// the wait registered (`PendingWaits`), so a hang names it.
    func owner(of account: AccountKey, in runtime: ProcessRuntime) async throws -> AccountRuntime {
        try await PendingWaits.shared.awaiting("the runtime to own \(account.rawValue)") { () async throws in
            try await self.acquired(account, in: runtime)
        }
    }

    /// Readers of `account`'s store under its sealing key.
    func readers(of account: AccountKey) throws -> ReaderPool {
        try ReaderPool(
            store: StoreLocation(root: paths, account: account), connections: .forRole(.host), profile: .host,
            sealing: custodian.sealingKey(for: account))
    }

    /// The registry row of `account`.
    func row(of account: AccountKey) async throws -> RegisteredAccount {
        guard case .found(let row) = try await registry.account(account) else {
            throw GuestScenarioError.noRow(account)
        }
        return row
    }

    /// The production sign-in composition of the environment, without a browser.
    @MainActor
    private func composition() -> SignInComposition {
        SignInComposition(environment: environment, authenticator: NoBrowser(), deviceName: SignInComposition.deviceName, locale: Locale(identifier: "en_US_POSIX"),
            created: { _ in })
    }

    /// The model's state once no task of the sheet runs any more.
    @MainActor
    private static func settled(_ model: SignInModel) async -> SignInState {
        while true {
            let state = model.state
            switch state {
            case .discovering, .working:
                await model.change(from: state)
            case .askingServer, .confirmingServer, .choosing, .showingDeviceGrant, .registrationRequested, .signedIn:
                return state
            }
        }
    }

    /// Builds the scenario's parts.
    private static func make(instance: TuwunelInstance, proxy: FaultProxy, host: any HostIdentitySource) async throws -> GuestScenario {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "guests"))
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let keychain = MemoryKeychain()
        let namespace = KeychainNamespace.testRun("w124-\(UUID().uuidString.prefix(8))")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: .system)
        let signals = LoopbackSignals(platform: CountingSignals())
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let credentials = CredentialStore(registry: registry)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: homeserver), credentials: credentials, transport: URLSessionTransport(appVersion: "test"),
                time: .system, receipts: .system, spill: .memoryOnly))
        let presenter = RecordingPresenter(center: SharedNotificationCenter(), build: BuildStamp(bytes: [9, 1]), label: "app")
        let board = HealthBoard()
        let environment = RuntimeEnvironment(
            role: .app, paths: paths,
            network: RuntimeNetwork(
                sender: coordinator, transfers: coordinator, bytes: CoordinatorNetwork(coordinator: coordinator),
                control: CoordinatorNetwork(coordinator: coordinator)),
            registry: registry, credentials: credentials,
            custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), signals: signals, systemEvents: NoSystemEvents(),
            presenter: presenter,
            authorization: AuthorizationMonitor(presenter: presenter, role: .interface, presence: ScenarioInput(), time: .system, sink: board),
            board: board, attention: AttentionSource(idle: ScenarioInput(), time: .system), time: .system, build: BuildStamp(bytes: [9, 1]),
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])),
            vocabulary: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"),
            temporary: TemporaryPlaintextRoot(url: try TestScratch.newFolder(named: "plaintext")),
            deliveredList: .shared, probe: NoHolderProbe(), resources: ResourceCensus(activity: .untracked))
        return GuestScenario(
            instance: instance, proxy: proxy, coordinator: coordinator, homeserver: homeserver, paths: paths, keychain: keychain,
            custodian: custodian, registry: registry, logouts: try await PendingServerLogouts.open(paths, profile: .host), environment: environment)
    }

    /// A scenario of its parts.
    private init(
        instance: TuwunelInstance, proxy: FaultProxy, coordinator: RequestCoordinator, homeserver: HomeserverURL, paths: FabricPaths,
        keychain: MemoryKeychain, custodian: KeyCustodian, registry: AccountRegistry, logouts: PendingServerLogouts,
        environment: RuntimeEnvironment
    ) {
        self.instance = instance
        self.proxy = proxy
        self.coordinator = coordinator
        self.homeserver = homeserver
        self.paths = paths
        self.keychain = keychain
        self.custodian = custodian
        self.registry = registry
        self.logouts = logouts
        self.environment = environment
    }
}

/// How a guest sign-in through the sheet went.
struct GuestSignIn: Sendable {
    /// The methods screen the sheet showed.
    let methods: SignInState
    /// Where it ended.
    let end: SignInState

    /// The created account, when the sheet ended signed in.
    var account: AccountKey? {
        guard case .signedIn(let account) = end else {
            return nil
        }
        return account
    }

    /// The options of the methods screen.
    var options: SignInOptions? {
        guard case .choosing(let options, _) = methods else {
            return nil
        }
        return options
    }
}

/// How a scenario's proxy ends `/sync` long polls.
enum GuestLongPolls: Sendable {
    /// tuwunel ends them at their server timeout, on its own clock; the proxy runs on real time.
    case server
    /// The proxy ends them on its virtual clock (`LongPollMode.virtual`): a long poll the server has no news for stays
    /// in flight, parked, until the test advances the clock past its timeout.
    case proxyClock

    /// The proxy's clock.
    var clock: ProxyClock {
        switch self {
        case .server: .real
        case .proxyClock: .virtual
        }
    }

    /// How the proxy's long polls end.
    var mode: LongPollMode {
        switch self {
        case .server: .upstream
        case .proxyClock: .virtual
        }
    }
}

/// Why a scenario could not answer.
enum GuestScenarioError: Error {
    /// The registry has no row for the account.
    case noRow(AccountKey)
    /// The runtime's ownership changes ended before it owned the account.
    case notAcquired(AccountKey)
}

/// The scenario has no browser: every browser sheet is unavailable, as in the test host.
struct NoBrowser: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}
