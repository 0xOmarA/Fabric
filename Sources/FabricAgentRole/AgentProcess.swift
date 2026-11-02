package import FabricAccount
package import FabricCore
internal import FabricNotify
package import FabricPlatform
package import FabricRuntime
package import FabricStore
package import Foundation

/// The headless role's composition root (backbone 10.3; PN 1.2.4): the parts that live as long as the process, and the
/// lifecycle built over them. Nothing here creates an account store, logs in or creates a registry row; the registry is
/// opened as the agent's writer, so the only transitions it can make are EI 1.8's agent rows.
///
/// ```swift
/// let process = try await AgentProcess.compose(options: options, bundle: .main)
/// let runtimes = try AgentRuntimes(process: process, safetyPasses: events)
/// let exit = await AgentLifecycle(parts: process.lifecycleParts(runtimes: runtimes)).run(events.events)
/// ```
package struct AgentProcess: Sendable {
    /// The launch settings: the role's clocks and the test-suite settings (production for every production bundle).
    package let options: AgentLaunchOptions
    /// The data root.
    package let paths: FabricPaths
    /// The process signals, looped back to this process.
    package let signals: LoopbackSignals
    /// The platform's signals, which the lifecycle also hears while no runtime forwards them.
    package let platformSignals: DistributedProcessSignals
    /// `registry.sqlite`, opened as the agent's writer.
    let registry: AccountRegistry
    /// The preference and the stamp.
    let preferences: DevicePreferences
    /// The server logouts the journal still owes.
    let logouts: PendingServerLogouts
    /// `agent.sqlite`.
    package let agentStore: AgentStatusStore
    /// The bundle's one notification presenter.
    package let presenter: UserNotificationPresenter
    /// Sleep, wake, session and path events, the process's one path monitor.
    let systemEvents: WorkspaceSystemEvents
    /// The running build and the build on disk.
    package let builds: BundleBuilds
    /// This bundle's path.
    let own: BundlePath
    /// The version the transport reports in its user agent.
    let appVersion: String

    /// Opens the process-long parts of `bundle` under `options`.
    package static func compose(options: AgentLaunchOptions, bundle: Bundle) async throws(AgentCompositionFailure) -> AgentProcess {
        let builds: BundleBuilds
        do {
            builds = try BundleBuilds(reader: BundleBuildReader(bundle: bundle), time: options.time)
        } catch {
            throw .notAnAssembledBundle(error)
        }
        let paths: FabricPaths
        do {
            paths = try options.paths()
        } catch {
            throw .dataRoot(error)
        }
        let presenter: UserNotificationPresenter
        do {
            presenter = try UserNotificationPresenter(bundle: bundle)
        } catch {
            throw .presenter(error)
        }
        let platformSignals = DistributedProcessSignals()
        let signals = LoopbackSignals(platform: platformSignals)
        let stores = try await openStores(paths, signals: signals)
        return AgentProcess(
            options: options, paths: paths, signals: signals, platformSignals: platformSignals, registry: stores.registry,
            preferences: stores.preferences, logouts: stores.logouts, agentStore: stores.agentStore, presenter: presenter,
            systemEvents: WorkspaceSystemEvents(), builds: builds, own: BundlePath(bundle.bundleURL),
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development")
    }

    /// The parts each episode's runtime is built over: this process's adapters, stores and running build.
    var episodeParts: AgentEpisodeParts {
        AgentEpisodeParts(
            options: options, paths: paths, signals: signals, registry: registry, logouts: logouts, agentStore: agentStore, presenter: presenter,
            systemEvents: systemEvents, build: builds.running, appVersion: appVersion)
    }

    /// The lifecycle's parts over this process, its episodes built by `runtimes`.
    package func lifecycleParts(runtimes: AgentRuntimes) -> AgentLifecycleParts {
        AgentLifecycleParts(
            lock: AgentRoleLock(paths: paths), recorder: AgentStatusRecorder(store: agentStore, build: builds.running, presenter: presenter),
            standing: AgentStandingReader(preferences: preferences, registry: registry, own: own),
            registration: ServiceManagementRegistration(), runtimes: runtimes, builds: builds,
            time: options.time)
    }

    /// Opens the registry (with PN's module), the preferences, the pending logouts and `agent.sqlite`.
    private static func openStores(_ paths: FabricPaths, signals: LoopbackSignals) async throws(AgentCompositionFailure) -> AgentStores {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registryWithDevicePreference
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "registry module set: \(error)")))
        }
        let registry: AccountRegistry
        let logouts: PendingServerLogouts
        do throws(RegistryFailure) {
            registry = try await AccountRegistry.open(paths, writer: .agent, profile: .agent, signals: signals, modules: modules)
            logouts = try await PendingServerLogouts.open(paths, profile: .agent)
        } catch {
            throw .registry(error)
        }
        do throws(StoreFailure) {
            let preferences = try await DevicePreferences.open(paths, profile: .agent, signals: signals)
            let agentStore = try await AgentStatusStore.open(paths, profile: .agent)
            try await agentStore.deleteAllActivations()
            return AgentStores(registry: registry, preferences: preferences, logouts: logouts, agentStore: agentStore)
        } catch {
            throw .store(error)
        }
    }
}

/// The stores the composition opens.
private struct AgentStores: Sendable {
    /// `registry.sqlite`.
    let registry: AccountRegistry
    /// The preference and the stamp.
    let preferences: DevicePreferences
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// `agent.sqlite`.
    let agentStore: AgentStatusStore
}

/// Why the headless role could not be composed; the process logs a fault and exits, and launchd restarts it after its
/// throttle.
package enum AgentCompositionFailure: Error, Sendable {
    /// The running bundle has no `FabricBuildID`: a process outside a bundle `bundle.sh` assembled.
    case notAnAssembledBundle(BuildReadError)
    /// The data root cannot be located.
    case dataRoot(FabricPathsError)
    /// The notification presenter could not be set up.
    case presenter(PresenterSetupError)
    /// `registry.sqlite` or the pending logouts could not be opened.
    case registry(RegistryFailure)
    /// `registry.sqlite`'s preference module or `agent.sqlite` could not be opened.
    case store(StoreFailure)
}
