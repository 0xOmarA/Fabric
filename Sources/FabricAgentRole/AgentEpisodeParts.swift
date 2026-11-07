package import FabricAccount
package import FabricCore
package import FabricNotify
package import FabricRuntime
package import FabricStore

/// The process-long parts each episode's runtime is built over (backbone 10.3; PN 1.2.5), by protocol where the agent
/// has a platform adapter, so `AgentRuntimes` composes an episode the same way over the agent's own adapters
/// (`AgentProcess.episodeParts`) and over a test's, which has no application bundle for UserNotifications.
///
/// ```swift
/// let runtimes = try AgentRuntimes(parts: process.episodeParts, safetyPasses: events)
/// ```
package struct AgentEpisodeParts: Sendable {
    /// The launch settings: the clocks, and the test-suite settings (production for every production bundle): data root,
    /// keychain namespace, data job.
    let options: AgentLaunchOptions
    /// The data root.
    let paths: FabricPaths
    /// The process signals.
    let signals: any ProcessSignals
    /// `registry.sqlite`, opened as the agent's writer.
    let registry: AccountRegistry
    /// The server logouts the journal still owes.
    let logouts: PendingServerLogouts
    /// `agent.sqlite`.
    let agentStore: AgentStatusStore
    /// The bundle's notification presenter.
    let presenter: any NotificationPresenter
    /// Sleep, wake, session and path events.
    let systemEvents: any SystemEvents
    /// The running build.
    let build: BuildStamp
    /// The version the transport reports in its user agent.
    let appVersion: String
    /// The process's homeserver clocks, which every episode's account contexts register into, so agent access reads the
    /// newest estimate whichever episode made it.
    let serverClocks = HomeserverClockBook()

    /// Parts from their values.
    package init(
        options: AgentLaunchOptions, paths: FabricPaths, signals: any ProcessSignals, registry: AccountRegistry, logouts: PendingServerLogouts,
        agentStore: AgentStatusStore, presenter: any NotificationPresenter, systemEvents: any SystemEvents, build: BuildStamp, appVersion: String
    ) {
        self.options = options
        self.paths = paths
        self.signals = signals
        self.registry = registry
        self.logouts = logouts
        self.agentStore = agentStore
        self.presenter = presenter
        self.systemEvents = systemEvents
        self.build = build
        self.appVersion = appVersion
    }
}
