package import FabricAccount
package import FabricCore
package import FabricMCP
package import FabricNet
package import FabricNotify
package import FabricPlatform
package import FabricRuntime
package import FabricStore
package import FabricSync
package import Foundation

/// The operating-system side of the agent role's composition (backbone 10.3; PN 1.2.4), as `AppSystem` is the app
/// role's: every part whose production value talks to macOS (UserNotifications, `DistributedNotificationCenter`,
/// `NSWorkspace`, Service Management, the Keychain, URL loading, the Mach service) or to the bundle on disk.
/// `AgentSystem.production` fills it from the running bundle; a test fills it with a scratch root and doubles, so the
/// rest of the role (stores, lifecycle, episodes, the relay, agent access) is the production code in both.
///
/// | Part | Production | Tests |
/// |------|------------|-------|
/// | clocks, data root, Keychain namespace, data job | `AgentLaunchOptions.read` | a manual clock, a scratch folder, a test-run namespace |
/// | builds | `BundleBuilds` over the running bundle | a fixed build that never changes on disk |
/// | presenter, response delegate | `UserNotificationPresenter` | a recording presenter |
/// | process signals | `DistributedProcessSignals` | the other role's in-process end |
/// | system events | `WorkspaceSystemEvents` | none |
/// | episodes' Keychain, wire, input idle, host | `SystemKeychain` (a test run's file in a suite bundle), `systemTransport`, `SystemInputIdle`, `HostIdentity` | `AgentEpisodeSystem` doubles |
/// | registration, launcher | `ServiceManagementRegistration`, `ApplicationLauncher` | recording doubles |
/// | agent access's listener | `XPCAccessListener` on `<bundle id>.mcp` | an in-process listener |
/// | the end of the lifecycle | `_exit(0)` (`ImmediateProcessExit`) | returns, so the role's tasks are cancelled and end |
/// | its own unified-log entries, for the app's log export | `OSLogExporter` | a test's entries |
///
/// ```swift
/// let system = try AgentSystem.production(options: options, bundle: .main)
/// let status = await composition.run(system)
/// ```
package struct AgentSystem: Sendable {
    /// The clocks, the data root, the Keychain namespace and the data job.
    package let options: AgentLaunchOptions
    /// The running build and the build of the bundle on disk.
    package let builds: any AgentBundleSource
    /// This copy's bundle path, which the registration stamp names (PN 1.2.3).
    package let own: BundlePath
    /// The version the transport reports in its user agent.
    package let appVersion: String
    /// The bundle's one notification presenter.
    package let presenter: any NotificationPresenter
    /// Registers the notification categories and installs the response delegate on the presenter.
    package let responses: any AgentResponseInstalling
    /// The cross-process signals of this user and channel.
    package let platformSignals: any ProcessSignals
    /// Sleep, wake, session and path events.
    package let systemEvents: any SystemEvents
    /// The parts each episode's runtime is built over that reach the system.
    package let episodes: AgentEpisodeSystem
    /// The agent's own background item.
    package let registration: any AgentRegistration
    /// Launches a fresh UI-role instance for an activation the relay hands over.
    package let launcher: any FreshInstanceLauncher
    /// Agent access's listener and how it starts.
    package let access: AgentAccessEndpoint
    /// What happens when the lifecycle ends: the process exits in production.
    package let exit: any ProcessExit
    /// This process's view of the unified log, which the agent writes when the app's "Export Logs…" asks (PN 1.14).
    package let logs: any ProcessLogSource

    /// Parts from their values.
    package init(
        options: AgentLaunchOptions, builds: any AgentBundleSource, own: BundlePath, appVersion: String, presenter: any NotificationPresenter,
        responses: any AgentResponseInstalling, platformSignals: any ProcessSignals, systemEvents: any SystemEvents, episodes: AgentEpisodeSystem,
        registration: any AgentRegistration, launcher: any FreshInstanceLauncher, access: AgentAccessEndpoint, exit: any ProcessExit,
        logs: any ProcessLogSource
    ) {
        self.options = options
        self.builds = builds
        self.own = own
        self.appVersion = appVersion
        self.presenter = presenter
        self.responses = responses
        self.platformSignals = platformSignals
        self.systemEvents = systemEvents
        self.episodes = episodes
        self.registration = registration
        self.launcher = launcher
        self.access = access
        self.exit = exit
        self.logs = logs
    }

    /// The parts of `bundle` under `options`: its builds, its notification presenter, the channel's signals, the login
    /// Keychain, the URL loading system, Service Management, the Mach service of agent access and `_exit`. Main-actor
    /// isolated, as the workspace's launcher is.
    @MainActor
    package static func production(options: AgentLaunchOptions, bundle: Bundle) throws(AgentCompositionFailure) -> AgentSystem {
        let builds: BundleBuilds
        do {
            builds = try BundleBuilds(reader: BundleBuildReader(bundle: bundle), time: options.time)
        } catch {
            throw .notAnAssembledBundle(error)
        }
        let presenter: UserNotificationPresenter
        do {
            presenter = try UserNotificationPresenter(bundle: bundle, time: options.time)
        } catch {
            throw .presenter(error)
        }
        let paths: FabricPaths
        do {
            paths = try options.paths()
        } catch {
            throw .dataRoot(error)
        }
        let keychain: any KeychainBackend
        do {
            keychain = try ProcessKeychain.backend(for: options.namespace, paths: paths, mark: SuiteMark(bundle: bundle))
        } catch {
            throw .suite(error)
        }
        let appVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let service = XPCAccessListener.serviceName(bundleIdentifier: bundle.bundleIdentifier ?? "app.fabric")
        let listener = XPCAccessListener(service: service, requirement: XPCAccessListener.helperRequirement(service: service))
        return AgentSystem(
            options: options, builds: builds, own: BundlePath(bundle.bundleURL), appVersion: appVersion, presenter: presenter,
            responses: PresenterResponses(presenter: presenter), platformSignals: DistributedProcessSignals(namespace: options.signalNamespace),
            systemEvents: WorkspaceSystemEvents(sources: SystemEventSources.system.adding(options.systemEvents)),
            episodes: .production(appVersion: appVersion, keychain: keychain),
            registration: options.agentJob.registration(bundle: bundle, environment: ProcessInfo.processInfo.environment),
            launcher: ApplicationLauncher(time: options.time, handsOver: .none), access: AgentAccessEndpoint(listener: listener) { listener.start() },
            exit: ImmediateProcessExit(), logs: OSLogExporter())
    }
}

/// The parts of one episode's runtime that reach the system (backbone 10.3; PN 1.2.5): the Keychain the custodian and
/// agent access's grant anchor read, the wire each episode's request coordinator sends over (built per episode over the
/// episode's census), the system-wide input idle, this Mac's host identity and the App Nap assertions.
package struct AgentEpisodeSystem: Sendable {
    /// The Keychain.
    package let keychain: any KeychainBackend
    /// Builds an episode's wire over its census.
    package let transport: any EpisodeTransportMaking
    /// System-wide input idle time.
    package let inputIdle: any InputIdleSource
    /// This Mac's host UUID and boot session.
    package let host: any HostIdentitySource
    /// App Nap assertions around sync batches and reconciler passes.
    package let activity: any ActivityAssertions

    /// Parts from their values.
    package init(
        keychain: any KeychainBackend, transport: any EpisodeTransportMaking, inputIdle: any InputIdleSource, host: any HostIdentitySource,
        activity: any ActivityAssertions
    ) {
        self.keychain = keychain
        self.transport = transport
        self.inputIdle = inputIdle
        self.host = host
        self.activity = activity
    }

    /// `keychain` (the login Keychain unless a suite bundle's test run keeps its own file, `ProcessKeychain`), the URL
    /// loading system reporting `appVersion`, the HID idle time, this Mac's identity and `ProcessInfo`'s activities.
    package static func production(appVersion: String, keychain: any KeychainBackend = SystemKeychain()) -> AgentEpisodeSystem {
        AgentEpisodeSystem(
            keychain: keychain, transport: SystemEpisodeTransport(appVersion: appVersion), inputIdle: SystemInputIdle(), host: HostIdentity(),
            activity: ProcessActivityAssertions())
    }
}

/// Builds the wire of one episode's request coordinator over the episode's own census (backbone 6.4, CR-W13-70).
package protocol EpisodeTransportMaking: Sendable {
    /// A wire whose response bodies count in `census`.
    func transport(census: ResourceCensus) -> any HTTPTransport
}

/// The URL loading system (`systemTransport`).
package struct SystemEpisodeTransport: EpisodeTransportMaking {
    /// The version the user agent reports.
    private let appVersion: String

    /// The URL loading system reporting `appVersion`.
    package init(appVersion: String) {
        self.appVersion = appVersion
    }

    /// A URL session over `census`.
    package func transport(census: ResourceCensus) -> any HTTPTransport {
        systemTransport(appVersion: appVersion, census: census)
    }
}

/// The running build, the build on disk and its changes (PN 1.4).
package protocol AgentBundleSource: AgentBuildSource {
    /// Every change of the bundle's `Info.plist` on disk.
    func changes() -> TrackedStream<DiskBuildChange>
}

extension BundleBuilds: AgentBundleSource {}

/// Registers the notification categories and installs the response delegate, before the lifecycle starts.
package protocol AgentResponseInstalling: Sendable {
    /// Registers the base categories and makes `delegate` the presenter's response delegate.
    func install(_ delegate: NotificationResponseDelegate) async
}

/// The bundle's `UserNotificationPresenter`.
struct PresenterResponses: AgentResponseInstalling {
    /// The presenter.
    let presenter: UserNotificationPresenter

    /// Registers the base vocabulary's categories, then installs `delegate`.
    func install(_ delegate: NotificationResponseDelegate) async {
        await presenter.registerCategories(vocabulary: .base)
        await presenter.install(delegate)
    }
}

/// Agent access's listener (agent access 3.4) and the call that starts it once the server is composed, so no client
/// connects to a server that is not there.
package struct AgentAccessEndpoint: Sendable {
    /// The listener.
    package let listener: any MCPListener
    /// Starts listening.
    package let start: @Sendable () -> Void

    /// `listener`, started by `start`.
    package init(listener: any MCPListener, start: @escaping @Sendable () -> Void) {
        self.listener = listener
        self.start = start
    }
}
