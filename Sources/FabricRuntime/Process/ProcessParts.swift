internal import FabricAccount
internal import FabricNotify
internal import FabricStore

/// The parts a `ProcessRuntime` is built from: the work conditions, the ownership coordinator with the role's
/// crash-loop count and liveness source, each account's readers and inbox, and the logout journal whose wipe leases
/// come from the coordinator (EI 1.11, PN 1.3.2).
struct ProcessParts: Sendable {
    /// The process's path and wakes.
    let conditions: ProcessConditions
    /// The ownership coordinator.
    let coordinator: OwnershipCoordinator
    /// Each account's readers and inbox.
    let accounts: ProcessAccounts
    /// The logout journal.
    let journal: RegistryJournalRunner

    /// The parts of a process over `environment` that uses `agent.sqlite` as `agentStatus` says.
    static func build(environment: RuntimeEnvironment, agentStatus: AgentStatusAccess, logouts: PendingServerLogouts) throws(CompositionFailure)
        -> ProcessParts
    {
        let conditions = ProcessConditions()
        let coordinator = try OwnershipCoordinator(
            environment: environment, conditions: conditions, crashLoop: crashLoop(of: agentStatus, build: environment.build),
            liveness: liveness(of: agentStatus))
        let custody = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        let journal = RegistryJournalRunner(
            parts: JournalParts(
                registry: environment.registry, logouts: logouts, custodian: environment.custodian,
                planner: StoreServerLogoutPlanner(
                    custody: custody, custodian: environment.custodian, paths: environment.paths, profile: ConnectionProfile(environment.role.processRole)),
                leases: coordinator, notifications: NotificationWipeAdapter(wipe: NotificationWipe(presenter: environment.presenter)),
                sender: environment.network.sender, signals: environment.signals, paths: environment.paths, time: environment.time, jitter: .random))
        return ProcessParts(
            conditions: conditions, coordinator: coordinator, accounts: ProcessAccounts(environment: environment, coordinator: coordinator),
            journal: journal)
    }

    /// The crash-loop count: kept only by the agent, which writes `agent.sqlite` (PN 1.10.2).
    private static func crashLoop(of access: AgentStatusAccess, build: BuildStamp) -> CrashLoopTracking {
        switch access {
        case .none, .reading: .notTracked
        case .writing(let store): .agent(store: store, build: build)
        }
    }

    /// Where the app reads the agent's yield liveness for its escalation (PN 1.3.3); nowhere in other roles.
    private static func liveness(of access: AgentStatusAccess) -> any YieldLivenessSource {
        switch access {
        case .none, .writing: NoYieldLiveness()
        case .reading(let store): store
        }
    }
}
