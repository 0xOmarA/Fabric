internal import FabricAccount
internal import FabricCore
internal import FabricNet
internal import FabricNotify
internal import FabricPlatform
internal import FabricRichText
package import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync

/// Builds the agent's runtime for each running episode (backbone 10.3; PN 1.2.5): the same `ProcessRuntime` the app
/// and the test host run, in role `.agent`, over the platform's adapters and a fresh set of per-episode parts (request
/// coordinator, health board, permission monitor), because a runtime that quit never runs again and its helpers'
/// streams end with it. The process-long parts (registry, `agent.sqlite`, presenter, signals, system events) are shared.
///
/// | Part | Value |
/// |---|---|
/// | Keychain | `SystemKeychain` under the channel's namespace (or a test run's, `AgentLaunchOptions`) |
/// | Signals | `LoopbackSignals` over `DistributedProcessSignals` |
/// | Presenter | `UserNotificationPresenter` |
/// | Attention | none (the agent has no attention source, C5) |
/// | Holder probe | none (the agent never escalates) |
/// | Activity | `ProcessActivityAssertions`: one `ProcessInfo` activity per sync batch and reconciler pass (PN 1.2.4) |
/// | Safety passes | the lifecycle's event feed, which reads the build on disk after each one (PN 1.4) |
/// | Data migrations | this build's, or the suite fixture `SuiteFootprintMigration` (`AgentLaunchOptions.dataJob`) |
///
/// The response router reaches accounts through `accounts`, which follows the newest episode; the runtime built at
/// composition is never run and only lends its accounts until the first episode starts.
package struct AgentRuntimes: AgentRuntimeFactory {
    /// The process-long parts.
    private let process: AgentProcess
    /// Hears every episode's safety passes.
    private let safetyPasses: any SafetyPassObserver
    /// The accounts the response router uses.
    package let accounts: EpisodeAccounts

    /// The factory of `process`, whose runtimes report their safety passes to `safetyPasses`, with a never-run runtime's
    /// accounts for the time before the first episode.
    package init(process: AgentProcess, safetyPasses: any SafetyPassObserver) throws(AgentStartFailure) {
        self.process = process
        self.safetyPasses = safetyPasses
        accounts = EpisodeAccounts(initial: try Self.runtime(of: process, safetyPasses: safetyPasses).accounts)
    }

    /// A runtime ready to run, over fresh per-episode parts; responses go through its accounts from now on.
    package func start() async throws(AgentStartFailure) -> any AgentRuntimeHandle {
        let runtime = try Self.runtime(of: process, safetyPasses: safetyPasses)
        await accounts.switchTo(runtime.accounts)
        return ProcessRuntimeHandle(runtime: runtime)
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

    /// A new runtime over fresh per-episode parts.
    private static func runtime(of process: AgentProcess, safetyPasses: any SafetyPassObserver) throws(AgentStartFailure) -> ProcessRuntime {
        let time = process.options.time
        let credentials = CredentialStore(registry: process.registry)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: RegistryEndpoints(registry: process.registry), credentials: credentials,
                transport: systemTransport(appVersion: process.appVersion), time: .system, receipts: time, spill: .accounts(process.paths)))
        let board = HealthBoard()
        let idle = SystemInputIdle()
        let environment = RuntimeEnvironment(
            role: .agent, paths: process.paths, network: RuntimeNetwork(coordinator: coordinator), registry: process.registry,
            credentials: credentials, custodian: KeyCustodian(backend: SystemKeychain(), namespace: process.options.namespace, time: .system),
            host: HostIdentity(), bindings: StoreBindingReader(profile: .agent), signals: process.signals, systemEvents: process.systemEvents,
            presenter: process.presenter,
            authorization: AuthorizationMonitor(presenter: process.presenter, role: .headless, presence: idle, time: time, sink: board),
            board: board, attention: AttentionSource(idle: idle, time: time), time: time, build: process.builds.running,
            renderer: NotificationTextRenderer(resolver: .main), vocabulary: Self.vocabulary, temporary: .current,
            uploadLimit: UnknownUploadLimit(), deliveredList: .shared, probe: NoHolderProbe(), activity: ProcessActivityAssertions(),
            safetyPasses: safetyPasses, migrations: try migrations(for: process.options.dataJob))
        do {
            return try ProcessRuntime(environment: environment, agentStatus: .writing(process.agentStore), logouts: process.logouts)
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

    /// Runs until stopped and every lease ended.
    func run() async {
        await runtime.run()
    }

    /// Yields every account as a `SIGTERM` stop does.
    func stop() async {
        await runtime.quit(.terminating)
    }
}
