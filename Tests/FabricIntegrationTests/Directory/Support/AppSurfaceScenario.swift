import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricUI
import Foundation

/// The app role's production composition over tuwunel (PLAN section 0, capability tests): a tenant of the test process's
/// shared server (`ScenarioServer`) behind the scenario's proxy listener, the production `AppProcess` over a scratch data root whose wire is the real URL loading system, an account
/// signed in through the production sign-in composition, the process's runtime owning it, and the account's
/// `AccountSurface` opened as the window opens it, its relay running. A test reaches a window backend through the
/// surface (`surface.forms`, `surface.links`), never by building it, so a backend that is built but not wired fails.
///
/// The process runs on one `ManualTimeSource` (`time`) that only the test moves, with no sync or retry jitter, and the
/// proxy listener runs on its virtual clock, so no timer of the app or of the proxy fires on its own (docs/TESTING.md 2):
/// a `/sync` long poll with no news stays open, and a test whose retry must fire advances `time` by the retry timer's
/// backoff. Setting up waits on signals only (the sign-in model's observed state, the coordinator's ownership changes),
/// never on a clock; the runner's watchdog is the hang guard of a setup that never completes.
@MainActor
final class AppSurfaceScenario {
    /// The server.
    let server: ScenarioServer
    /// The proxy every request of the app goes through; its log is the wire the server saw.
    let proxy: FaultProxy
    /// The app's process.
    let process: AppProcess
    /// The signed-in account's surface.
    let surface: AccountSurface
    /// The signed-in user.
    let user: TestAccount
    /// The clocks of the process, which only the test moves.
    let time: ManualTimeSource
    /// The runtime's run.
    private let running: Task<Void, Never>
    /// The relay's run.
    private let relaying: Task<Void, Never>

    /// Runs `body` with `user` of a server of `configuration` signed in to the production app composition, and tears
    /// everything down. `rules` go on the proxy before the sign-in, so the app sees the server through them from its
    /// first request (a `/versions` answer the sign-in records); `wire` says what the app's URL loading system reaches
    /// besides the proxy. The server is a tenant of the shared one, or the scenario's own when it loads the test's own
    /// appservice registration or `use` asks for one.
    static func with<Result: Sendable>(
        _ configuration: ServerConfiguration = .standard, use requested: ServerUse = .tenant, user prefix: String,
        rules: [ScenarioProxyRule] = [], wire: ScenarioWire = .direct, _ body: @MainActor (AppSurfaceScenario) async throws -> Result
    ) async throws -> Result {
        let use: ServerUse =
            switch configuration.appservice {
            case .none: requested
            case .registered: .own(reason: "the server loads the test's own appservice registration")
            }
        let server = try await ScenarioServer.open(configuration, use: use)
        let proxy: FaultProxy
        do {
            proxy = try await server.proxy(clock: .virtual)
        } catch {
            await server.close(retaining: .keep)
            throw error
        }
        let result: Swift.Result<Result, any Error>
        do {
            for rule in rules {
                _ = try await proxy.addRule(rule.match, rule.fault)
            }
            let scenario = try await make(server: server, proxy: proxy, user: prefix, wire: wire)
            let outcome: Swift.Result<Result, any Error>
            do {
                outcome = .success(try await body(scenario))
            } catch {
                outcome = .failure(error)
            }
            await scenario.stop()
            result = outcome
        } catch {
            result = .failure(error)
        }
        return try await server.close(proxy, after: result)
    }

    /// Opens the process over a scratch root with the transport `wire` names, signs `prefix`'s new user in through the
    /// production sign-in sheet, waits for the coordinator's ownership change that says the runtime owns the account,
    /// and opens its surface.
    private static func make(server: ScenarioServer, proxy: FaultProxy, user prefix: String, wire: ScenarioWire) async throws
        -> AppSurfaceScenario
    {
        let user = try await server.registerUser(prefix: prefix)
        let time = ManualTimeSource()
        let system = AppSystem(
            paths: FabricPaths(root: try TestScratch.newFolder(named: "app-surface")), namespace: .testRun("a35-\(UUID().uuidString.prefix(8))"),
            keychain: MemoryKeychain(), transport: try wire.transport(serverName: server.serverName, proxy: proxy.url),
            presenter: RecordingPresenter(center: SharedNotificationCenter(), build: BuildStamp(bytes: [9, 2]), label: "app"),
            platformSignals: CountingSignals(), systemEvents: NoSystemEvents(), inputIdle: ScenarioInput(), host: LogoutHost(),
            build: BuildStamp(bytes: [9, 2]), probe: NoHolderProbe(), registration: .skipped, migrations: .current, time: time.timeSource,
            syncJitter: .none)
        let process = try await AppProcess.open(system)
        let changes = process.runtime.coordinator.stateChanges()
        let running = Task { await process.runtime.run() }
        do {
            let account = try await signIn(user, at: try HomeserverURL(validating: proxy.url.absoluteString), environment: process.environment)
            try await untilOwned(account, by: process, changes: changes)
            guard let row = await process.listedAccounts().accounts?.first(where: { $0.key == account }),
                case .opened(let surface) = await AccountSurface.open(row, process: process)
            else {
                throw AppSurfaceScenarioError.surfaceUnavailable
            }
            let relay = surface.relay
            let relaying = Task { await relay.run() }
            return AppSurfaceScenario(
                server: server, proxy: proxy, process: process, surface: surface, user: user, time: time, running: running, relaying: relaying)
        } catch {
            await process.runtime.quit(.terminating)
            await running.value
            throw error
        }
    }

    /// Returns once `process`'s runtime owns `account`: at once when it does, otherwise at the ownership change of
    /// `changes` (subscribed before the runtime started, so none is missed) that says so. Cancellation ends the wait with
    /// `CancellationError`; a change that never comes is the runner's watchdog's to report.
    private static func untilOwned(_ account: AccountKey, by process: AppProcess, changes: TrackedStream<OwnershipChange>) async throws {
        guard await process.runtime.coordinator.runtime(of: account) == nil else {
            return
        }
        for await change in changes where change.account == account {
            if case .owning = change.state {
                return
            }
        }
        throw CancellationError()
    }

    /// Signs `user` in with its password through the production sign-in composition of `environment`; the account it
    /// created. The wait follows the sheet's own state changes, so it takes as long as the server does.
    private static func signIn(_ user: TestAccount, at homeserver: HomeserverURL, environment: RuntimeEnvironment) async throws -> AccountKey {
        let state = await passwordSignIn(user, at: homeserver, environment: environment)
        guard case .signedIn(let account) = state else {
            throw AppSurfaceScenarioError.notSignedIn("\(state)")
        }
        return account
    }

    /// The password sign-in on the main actor, where the sheet's model lives.
    private static func passwordSignIn(_ user: TestAccount, at homeserver: HomeserverURL, environment: RuntimeEnvironment) async -> SignInState {
        let signIn = SignInComposition(environment: environment, authenticator: NoBrowser(), deviceName: SignInComposition.deviceName, locale: Locale(identifier: "en_US_POSIX"),
            created: { _ in })
        signIn.model.submitServer(homeserver.baseText)
        _ = await settled(signIn.model)
        signIn.model.signIn(user: user.userID.rawValue, password: user.password)
        return await settled(signIn.model)
    }

    /// The sign-in model's state once no task of the sheet runs any more.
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

    /// A scenario of its parts.
    private init(
        server: ScenarioServer, proxy: FaultProxy, process: AppProcess, surface: AccountSurface, user: TestAccount, time: ManualTimeSource,
        running: Task<Void, Never>, relaying: Task<Void, Never>
    ) {
        self.server = server
        self.proxy = proxy
        self.process = process
        self.surface = surface
        self.user = user
        self.time = time
        self.running = running
        self.relaying = relaying
    }

    /// Stops the relay and the runtime.
    private func stop() async {
        relaying.cancel()
        await relaying.value
        await process.runtime.quit(.terminating)
        await running.value
    }
}

/// A proxy rule a scenario installs before its sign-in.
struct ScenarioProxyRule: Sendable {
    /// The requests it applies to.
    let match: ProxyMatch
    /// What it does to them.
    let fault: ProxyFault
}

/// What the app's wire reaches besides the proxy, whose address the sign-in names as the homeserver.
enum ScenarioWire: Sendable {
    /// The production URL loading system as it is.
    case direct
    /// The production URL loading system behind `RoutingTransport`, which sends a request to `https://<server name>`
    /// (what the app derives from a bare server name, such as a policy server's `/.well-known/matrix/policy_server`)
    /// to the proxy instead, as DNS and TLS for the server name would: the proxy can then answer it.
    case serverNameThroughProxy

    /// The transport of this wire for a server named `serverName` behind the proxy at `proxy`.
    func transport(serverName: String, proxy: URL) throws -> any HTTPTransport {
        switch self {
        case .direct:
            return URLSessionTransport(appVersion: "test")
        case .serverNameThroughProxy:
            guard let origin = URL(string: "https://\(serverName)") else {
                throw AppSurfaceScenarioError.unroutableServerName(serverName)
            }
            return RoutingTransport(routes: [origin: proxy])
        }
    }
}

/// Why the scenario could not be set up.
enum AppSurfaceScenarioError: Error {
    /// The server name makes no `https` origin.
    case unroutableServerName(String)
    /// The sign-in did not end signed in.
    case notSignedIn(String)
    /// The account's surface could not be opened.
    case surfaceUnavailable
}
