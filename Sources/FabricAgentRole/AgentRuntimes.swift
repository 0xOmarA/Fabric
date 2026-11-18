internal import FabricAccount
internal import FabricCore
internal import FabricNet
internal import FabricNotify
internal import FabricPlatform
internal import FabricRichText
package import FabricRuntime
internal import FabricSearch
internal import FabricSearchWiring
internal import FabricStore
internal import FabricStringsBase
internal import FabricSync

/// Builds the agent's runtime for each running episode (backbone 10.3; PN 1.2.5): the same `ProcessRuntime` the app
/// and the test host run, in role `.agent`, over the platform's adapters and a fresh set of per-episode parts (request
/// coordinator, health board, permission monitor), because a runtime that quit never runs again and its helpers'
/// streams end with it. The process-long parts (registry, `agent.sqlite`, presenter, signals, system events, the Keychain
/// custodian and the homeserver clocks) are shared.
///
/// | Part | Value |
/// |---|---|
/// | Clocks | `AgentLaunchOptions.time`, for every part (coordinator, custodian, permission monitor, attention, safety pass) |
/// | Keychain, wire, input idle, host | `AgentEpisodeSystem`: `SystemKeychain` under the channel's namespace (or a test run's, `AgentLaunchOptions`), `systemTransport` over the episode's census, `SystemInputIdle`, `HostIdentity` |
/// | Signals | `LoopbackSignals` over `DistributedProcessSignals` |
/// | Presenter | `UserNotificationPresenter` |
/// | Attention | none (the agent has no attention source, C5) |
/// | Holder probe | none (the agent never escalates) |
/// | Activity | `AgentEpisodeSystem.activity`, `ProcessActivityAssertions` in production: one `ProcessInfo` activity per sync batch and reconciler pass (PN 1.2.4) |
/// | Safety passes | the lifecycle's event feed, which reads the build on disk after each one (PN 1.4) |
/// | Data migrations | this build's, or the suite fixture `SuiteFootprintMigration` (`AgentLaunchOptions.dataJob`) |
///
/// The response router reaches accounts through `accounts`, which follows the newest episode; the runtime built at
/// composition is never run and only lends its accounts until the first episode starts.
package struct AgentRuntimes: AgentRuntimeFactory {
    /// The process-long parts every episode is built over.
    private let parts: AgentEpisodeParts
    /// Hears every episode's safety passes.
    private let safetyPasses: any SafetyPassObserver
    /// The accounts the response router uses.
    package let accounts: ProcessAccess

    /// The factory of `process`, whose runtimes report their safety passes to `safetyPasses`, with a never-run runtime's
    /// accounts for the time before the first episode.
    package init(process: AgentProcess, safetyPasses: any SafetyPassObserver) throws(AgentStartFailure) {
        try self.init(parts: process.episodeParts, safetyPasses: safetyPasses)
    }

    /// The factory over `parts`, whose runtimes report their safety passes to `safetyPasses`; the agent's composition
    /// passes its process's parts, a test passes parts it opened itself (no application bundle is needed).
    package init(parts: AgentEpisodeParts, safetyPasses: any SafetyPassObserver) throws(AgentStartFailure) {
        self.parts = parts
        self.safetyPasses = safetyPasses
        accounts = ProcessAccess(initial: try Self.runtime(of: parts, safetyPasses: safetyPasses))
    }

    /// A runtime ready to run, over fresh per-episode parts; responses go through its accounts from now on.
    package func start() async throws(AgentStartFailure) -> any AgentRuntimeHandle {
        let runtime = try Self.runtime(of: parts, safetyPasses: safetyPasses)
        await accounts.switchTo(ProcessAccess.Episode(runtime: runtime))
        return ProcessRuntimeHandle(runtime: runtime, access: accounts)
    }

    /// The data migrations `job` asks for.
    package static func migrations(for job: AgentDataJob) throws(AgentStartFailure) -> DataMigrationSet {
        switch job {
        case .released:
            return .current
        case .footprintFixture:
            do {
                return try DataMigrationSet([SuiteFootprintMigration()])
            } catch {
                throw .composition(String(describing: error))
            }
        }
    }

    /// The environment of one episode over `parts`, with fresh per-episode parts: the table above, in role `.agent`.
    package static func environment(of parts: AgentEpisodeParts, safetyPasses: any SafetyPassObserver) throws(AgentStartFailure) -> RuntimeEnvironment {
        let time = parts.options.time
        let credentials = CredentialStore(registry: parts.registry)
        let census = ResourceCensus(activity: time.activity)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: RegistryEndpoints(registry: parts.registry), credentials: credentials,
                transport: parts.system.transport.transport(census: census), time: time, receipts: time,
                spill: .accounts(parts.paths), census: census))
        let board = HealthBoard()
        let idle = parts.system.inputIdle
        return RuntimeEnvironment(
            role: .agent, paths: parts.paths, network: RuntimeNetwork(coordinator: coordinator), registry: parts.registry,
            credentials: credentials, custodian: parts.custodian,
            host: parts.system.host, bindings: StoreBindingReader(profile: .agent), signals: parts.signals, systemEvents: parts.systemEvents,
            presenter: parts.presenter,
            authorization: AuthorizationMonitor(presenter: parts.presenter, role: .headless, presence: idle, time: time, sink: board),
            board: board, attention: AttentionSource(idle: idle, time: time), time: time, build: parts.build,
            renderer: NotificationTextRenderer(resolver: .main), vocabulary: Self.vocabulary, temporary: .current,
            deliveredList: .shared, probe: NoHolderProbe(), resources: census,
            activity: parts.system.activity,
            safetyPasses: safetyPasses, migrations: try migrations(for: parts.options.dataJob), serverClocks: parts.serverClocks,
            grantPresence: RegistryGrantPresence(paths: parts.paths, profile: .agent),
            search: MessageSearchEngines(choice: parts.options.searchEngine, searchFile: SearchFileEngines(now: { time.mac.now().milliseconds })))
    }

    /// A new runtime over fresh per-episode parts.
    private static func runtime(of parts: AgentEpisodeParts, safetyPasses: any SafetyPassObserver) throws(AgentStartFailure) -> ProcessRuntime {
        let environment = try environment(of: parts, safetyPasses: safetyPasses)
        do {
            return try ProcessRuntime(environment: environment, agentStatus: .writing(parts.agentStore), logouts: parts.logouts)
        } catch {
            throw .composition(String(describing: error))
        }
    }

    /// The localised words projections insert into notification texts.
    private static var vocabulary: ProjectionVocabulary {
        ProjectionVocabulary(
            spoiler: L10n.a11ySpoiler(), hiddenSpoiler: L10n.a11yHiddenSpoiler(), quote: L10n.a11yQuote(), codeBlock: L10n.a11yCodeBlock(),
            listItem: L10n.a11yListItem())
    }
}

/// One episode's `ProcessRuntime`.
struct ProcessRuntimeHandle: AgentRuntimeHandle {
    /// The runtime.
    let runtime: ProcessRuntime
    /// The process's access, idle again once the episode's runtime ended.
    let access: ProcessAccess

    /// Applies the standing's ownership plan to the runtime's coordinator.
    func apply(_ plan: OwnershipPlan) async {
        await runtime.apply(plan)
    }

    /// Runs until stopped and every lease ended; senders then wait for the next episode.
    func run() async {
        await runtime.run()
        await access.episodeEnded()
    }

    /// Yields every account as a `SIGTERM` stop does.
    func stop() async {
        await runtime.quit(.terminating)
    }
}
