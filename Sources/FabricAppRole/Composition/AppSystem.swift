package import FabricAccount
package import FabricCore
package import FabricNet
package import FabricNotify
package import FabricPlatform
package import FabricRuntime
package import FabricSearch
internal import FabricSearchWiring
package import FabricStore
package import FabricSync
package import Foundation

/// The operating-system side of the app role's composition (backbone 10.3): every part whose production value talks to
/// macOS (Keychain, URL loading, UserNotifications, `DistributedNotificationCenter`, `NSWorkspace`, Service
/// Management) or to the bundle on disk. `AppSystem.production` fills it from the running bundle; tests fill it with
/// scratch roots and doubles, so the rest of the composition (stores, runtime, launch path, window) is the production
/// code in both.
///
/// | Part | Production | Tests |
/// |------|------------|-------|
/// | data root, Keychain namespace | `AppLaunchOptions` | a scratch folder, a test-run namespace |
/// | Keychain | `SystemKeychain`, or a test run's keychain file in a suite bundle (`ProcessKeychain`) | an in-memory backend |
/// | wire | `systemTransport` | a counting transport |
/// | presenter | `UserNotificationPresenter` | a recording presenter |
/// | process signals | `DistributedProcessSignals` | `LocalOnlySignals` |
/// | system events, input idle | `WorkspaceSystemEvents`, `SystemInputIdle` | none, recent input |
/// | registrar | `ServiceManagementRegistration` and `RunningProcessProbe` (unless `--no-agent-registration`) | skipped |
///
/// ```swift
/// let system = try AppSystem.production(options: options, bundle: .main, presenter: presenter, time: time)
/// let process = try await AppProcess.open(system)
/// ```
nonisolated package struct AppSystem: Sendable {
    /// The data root.
    package let paths: FabricPaths
    /// The Keychain namespace of the sealing keys.
    package let namespace: KeychainNamespace
    /// The Keychain.
    package let keychain: any KeychainBackend
    /// The wire under the request coordinator.
    package let transport: any HTTPTransport
    /// The bundle's notification presenter.
    package let presenter: any NotificationPresenter
    /// The cross-process signals of this user and channel.
    package let platformSignals: any ProcessSignals
    /// Sleep, wake, session and path events.
    package let systemEvents: any SystemEvents
    /// System-wide input idle time.
    package let inputIdle: any InputIdleSource
    /// This Mac's host UUID and boot session.
    package let host: any HostIdentitySource
    /// The running build's identity.
    package let build: BuildStamp
    /// Confirms a lock holder before escalation (PN 1.3.3).
    package let probe: any HolderProbe
    /// The agent registrar's platform side, or none when registration is skipped.
    package let registration: RegistrationSetup
    /// The data migrations every account registers (`current` in production, DC 2.6).
    package let migrations: DataMigrationSet
    /// The clocks.
    package let time: TimeSource
    /// The backoff jitter of the owners' sync engines: `random` in production; a test that drives sync's backoff on
    /// its clock fixes it (backbone 4.6).
    package let syncJitter: SyncJitter
    /// Where a one-off location message reads this Mac's position (R084): Core Location in production; a fixed source
    /// elsewhere, so nothing outside the app ever shows the location permission prompt.
    package let location: any LocationSource
    /// The process's census (backbone 6.4, CR-W13-70), over `time`'s activity: the runtime's `RuntimeEnvironment.resources`
    /// and the census the coordinator and, in production, the transport count in.
    package let census: ResourceCensus
    /// The folder whose `Fabric/<pid>/` holds the process's decrypted and rewritten media while they are used, and the
    /// send pipeline's upload plaintext (ES 1.5.6, DC 12.5): the process's temporary folder in production, a scratch
    /// folder in tests (BB 1.7).
    package let temporary: TemporaryPlaintextRoot
    /// When the runtime's launch sweep of ended processes' decrypted files starts: at once, beside the account loop; a
    /// test holds it open to show that a sign-in's ownership does not wait for it.
    package var plaintextSweep = PlaintextSweepStart.atLaunch
    /// Whose lock and sleep the presence attendance follows: the Mac's own, unless a test copy's stand-in person decides
    /// (`attendanceSession(for:)`), so that a copy's presence never depends on what the person at this Mac does.
    package var attendanceSession = AttendanceSession.followed
    /// The message search engines selected by the launch options.
    package var search = MessageSearchEngines(choice: .shipped)
    /// Whether the history sync runs: the launch options' choice (on in production); off in a system a test builds.
    package var historyFetch = HistoryFetchChoice.suiteDefault
    /// Where the search move reads the power: this Mac's in production; on battery, always, in a system a test builds.
    package var searchMovePower = SearchMovePowerReading.fixed(.battery)
    /// Whether the connection is limited, for the history sync: the Mac's path monitor in a launched app, never limited in a
    /// system a test builds.
    package var historyPower: any HistoryFetchPower = SystemHistoryFetchPower()
    package var historyDisk: (any HistoryFetchDisk)?
    package var historyNetwork: any HistoryFetchNetwork = UnlimitedHistoryFetchNetwork()

    /// Parts from their values with a census of their own over `time`'s activity; a process without a location source
    /// of its own has location unavailable.
    package init(
        paths: FabricPaths, namespace: KeychainNamespace, keychain: any KeychainBackend, transport: any HTTPTransport,
        presenter: any NotificationPresenter, platformSignals: any ProcessSignals, systemEvents: any SystemEvents, inputIdle: any InputIdleSource,
        host: any HostIdentitySource, build: BuildStamp, probe: any HolderProbe, registration: RegistrationSetup, migrations: DataMigrationSet,
        time: TimeSource, syncJitter: SyncJitter, location: any LocationSource = FixedLocationSource(.refused(.restricted)),
        temporary: TemporaryPlaintextRoot = .current
    ) {
        self.init(
            paths: paths, namespace: namespace, keychain: keychain, transport: transport, presenter: presenter, platformSignals: platformSignals,
            systemEvents: systemEvents, inputIdle: inputIdle, host: host, build: build, probe: probe, registration: registration,
            migrations: migrations, time: time, syncJitter: syncJitter, location: location, census: ResourceCensus(activity: time.activity),
            temporary: temporary)
    }

    /// Parts from their values with `census`, which the parts built before it (the transport) already count in.
    package init(
        paths: FabricPaths, namespace: KeychainNamespace, keychain: any KeychainBackend, transport: any HTTPTransport,
        presenter: any NotificationPresenter, platformSignals: any ProcessSignals, systemEvents: any SystemEvents, inputIdle: any InputIdleSource,
        host: any HostIdentitySource, build: BuildStamp, probe: any HolderProbe, registration: RegistrationSetup, migrations: DataMigrationSet,
        time: TimeSource, syncJitter: SyncJitter, location: any LocationSource, census: ResourceCensus,
        temporary: TemporaryPlaintextRoot = .current
    ) {
        self.temporary = temporary
        self.census = census
        self.location = location
        self.paths = paths
        self.namespace = namespace
        self.keychain = keychain
        self.transport = transport
        self.presenter = presenter
        self.platformSignals = platformSignals
        self.systemEvents = systemEvents
        self.inputIdle = inputIdle
        self.host = host
        self.build = build
        self.probe = probe
        self.registration = registration
        self.migrations = migrations
        self.time = time
        self.syncJitter = syncJitter
    }

    /// The parts of the running bundle under `options` on the role's clocks `time` (the system's, chosen once by the
    /// role's entry point, which hands the same `TimeSource` to `InterfaceParts`); `presenter` is the bundle's one
    /// notification presenter, created by the role's entry point before `finishLaunching` so its response delegate is
    /// installed in time. The input idle source is the system's, unless `attention` is a test copy's stand-in, which the
    /// role's entry point shares with the window.
    package static func production(
        options: AppLaunchOptions, bundle: Bundle, presenter: any NotificationPresenter, time: TimeSource, attention: AttentionReading = .observed
    ) throws(AppCompositionFailure) -> AppSystem {
        let paths: FabricPaths
        do {
            paths = try options.paths()
        } catch {
            throw .dataRoot(error)
        }
        let build: BuildStamp
        do {
            build = try BundleBuildReader(bundle: bundle).runningBuild()
        } catch {
            throw .notAnAssembledBundle(error)
        }
        let keychain: any KeychainBackend
        do {
            keychain = try ProcessKeychain.backend(for: options.namespace, paths: paths, mark: SuiteMark(bundle: bundle))
        } catch {
            throw .suite(error)
        }
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let registration: RegistrationSetup =
            switch options.registration {
            case .reconcile:
                .reconcile(
                    options.agentJob.registration(bundle: bundle, environment: ProcessInfo.processInfo.environment),
                    own: RegistrationStamp(build: build, path: BundlePath(bundle.bundleURL)))
            case .skipped: .skipped
            }
        let census = ResourceCensus(activity: time.activity)
        let events = WorkspaceSystemEvents(sources: SystemEventSources.system.adding(options.systemEvents))
        var system = AppSystem(
            paths: paths, namespace: options.namespace, keychain: keychain,
            transport: systemTransport(appVersion: version, census: census, trust: options.trust),
            presenter: presenter, platformSignals: DistributedProcessSignals(namespace: options.signalNamespace),
            systemEvents: events,
            inputIdle: attention.inputIdle(observed: SystemInputIdle()),
            host: HostIdentity(), build: build, probe: RunningProcessProbe(), registration: registration, migrations: .current, time: time,
            syncJitter: .random, location: options.location.source(time: time), census: census)
        system.attendanceSession = attendanceSession(for: attention)
        let mac = time.mac
        system.search = MessageSearchEngines(choice: options.searchEngine, searchFile: SearchFileEngines(now: { mac.now().milliseconds }))
        system.historyFetch = options.historyFetch
        system.searchMovePower = .system
        system.historyNetwork = events
        if case .suite = SuiteMark(bundle: bundle),
           let reading = SuiteHistoryResources(ProcessInfo.processInfo.environment["FABRIC_SUITE_HISTORY_RESOURCE"]) {
            system.historyPower = reading
            system.historyDisk = reading
        }
        return system
    }

    /// Whose lock and sleep the attendance follows under `attention`: the Mac's own as observed, none under a stand-in.
    package static func attendanceSession(for attention: AttentionReading) -> AttendanceSession {
        switch attention {
        case .observed: .followed
        case .standIn: .standIn
        }
    }
}

/// Whether the app runs the agent registrar (PN 1.2.3), and over what.
nonisolated package enum RegistrationSetup: Sendable {
    /// It reconciles through this background item for the copy `own`.
    case reconcile(any AgentRegistration, own: RegistrationStamp)
    /// It never runs (suite bundles, tests).
    case skipped
}

/// Why the app role could not be composed; the process logs a fault and shows what it can.
nonisolated package enum AppCompositionFailure: Error, Sendable {
    /// The data root cannot be located.
    case dataRoot(FabricPathsError)
    /// A test copy asked for what only the real app may use (`SuiteIsolation`).
    case suite(SuiteRefusal)
    /// The running bundle has no `FabricBuildID`: a process outside a bundle `bundle.sh` assembled.
    case notAnAssembledBundle(BuildReadError)
    /// `registry.sqlite` or the pending logouts could not be opened.
    case registry(RegistryFailure)
    /// `registry.sqlite`'s preference module, `agent.sqlite` or `ui.sqlite` could not be opened.
    case store(StoreFailure)
    /// The process runtime could not be built.
    case runtime(CompositionFailure)
}

/// Device readings for an isolated history-sync rehearsal.
private struct SuiteHistoryResources: HistoryFetchPower, HistoryFetchDisk {
    let lowPower: Bool

    init?(_ fixture: String?) {
        switch fixture {
        case "lowPower": lowPower = true
        case "lowDisk": lowPower = false
        default: return nil
        }
    }

    func reading() -> PowerReading { PowerReading(source: .unknown, lowPowerMode: lowPower) }
    func freeBytes() -> Int64? { lowPower ? nil : 0 }
}
