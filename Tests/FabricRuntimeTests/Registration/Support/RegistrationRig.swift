import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization

/// One root with the registry (and PN's preference module), `agent.sqlite`, a launchd stand-in and a process probe, for
/// the registrar's tests (PN-T22).
struct RegistrationRig {
    /// The data root.
    let paths: FabricPaths
    /// The signals the preference writes post.
    let signals: RecordedSignals
    /// `registry.sqlite`.
    let registry: AccountRegistry
    /// The preference and the stamp.
    let preferences: DevicePreferences
    /// `agent.sqlite`.
    let agentStore: AgentStatusStore
    /// The process probe's answers.
    let probe = ScriptedProbe()
    /// The time source the registrar verifies on; its awake time moves only when a test advances it.
    let time = ManualTimeSource()

    /// A rig over a new scratch root with agent access as `access` says: written `off` (the default) keeps every case of
    /// PN 1.2.3 as it was before agent access (background delivery alone decides); written `on` runs agent access 2.3's
    /// serving rows; `unwritten` leaves the shipped default. The setup's own write posts nothing the tests read.
    static func make(agentAccess access: RigAgentAccess = .written(.off)) async throws -> RegistrationRig {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "registration-root"))
        let signals = RecordedSignals()
        let registry = try await AccountRegistry.open(
            paths, writer: .app, profile: .host, signals: signals, modules: try SchemaModuleSet.registryWithDevicePreference)
        if case .written(let preference) = access {
            try await DevicePreferences.open(paths, profile: .host, signals: RecordedSignals()).setAgentAccess(preference)
        }
        let preferences = try await DevicePreferences.open(paths, profile: .host, signals: signals)
        let agentStore = try await AgentStatusStore.open(paths, profile: .host)
        return RegistrationRig(paths: paths, signals: signals, registry: registry, preferences: preferences, agentStore: agentStore)
    }

    /// A rig of its parts.
    private init(
        paths: FabricPaths, signals: RecordedSignals, registry: AccountRegistry, preferences: DevicePreferences, agentStore: AgentStatusStore
    ) {
        self.paths = paths
        self.signals = signals
        self.registry = registry
        self.preferences = preferences
        self.agentStore = agentStore
    }

    /// The build of the copy under test.
    static let build = BuildStamp(bytes: Array(repeating: 7, count: 16))
    /// An older build.
    static let olderBuild = BuildStamp(bytes: Array(repeating: 6, count: 16))
    /// The copy under test.
    static let path = BundlePath(stored: "/Applications/Fabric.app")
    /// Another copy of the same channel.
    static let otherPath = BundlePath(stored: "/Users/someone/Downloads/Fabric.app")
    /// The stamp the copy under test writes.
    static let own = RegistrationStamp(build: build, path: path)
    /// The production verification bound for an item found registered, which the tests advance through on the manual
    /// source.
    static let bound = VerificationTiming.production.bound
    /// The production wait for the agent of a registration the registrar made itself.
    static let registrationBound = VerificationTiming.production.afterRegistration

    /// Adds an `active` account to the registry.
    func addAccount() async throws {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let row = try await registry.create(
            NewRegistration(
                key: account, userId: try UserId("@alice:fabric.test"), deviceId: try DeviceId("REGISTRARDEV"),
                homeserver: try HomeserverURL(validating: "https://registrar.invalid")))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw RegistrationRigError.registry
        }
    }

    /// A launchd stand-in whose item starts with `status` and whose agent does what `agent` says; `status()` first gives
    /// the `scripted` answers, in order.
    func launchd(
        status: AgentRegistrationStatus, agent: StandInAgent, scripted: [AgentRegistrationStatus] = [], holdsFirstRegister: Bool = false
    ) -> LaunchdStandIn {
        LaunchdStandIn(status: status, agent: agent, rig: self, scripted: scripted, holdsFirstRegister: holdsFirstRegister)
    }

    /// A registrar for the copy under test over `registration`.
    func registrar(_ registration: any AgentRegistration) -> AgentRegistrar {
        AgentRegistrar(
            registration: registration, preferences: preferences, accounts: registry, agentStatus: agentStore, probe: probe, own: Self.own,
            time: time.timeSource)
    }

    /// `registrar`'s reconcile started as a tracked task of the rig's time source and settled, with no time passed.
    func startReconcile(_ registrar: AgentRegistrar) async -> Task<Result<RegistrationState, RegistrarFailure>, Never> {
        await start("test.registrar.reconcile") { () async throws(RegistrarFailure) -> RegistrationState in try await registrar.reconcile() }
    }

    /// `registrar`'s reconcile with the awake time advanced through every verification window, where a reconcile that
    /// accepts no agent gives up.
    func reconcileThroughBothWindows(_ registrar: AgentRegistrar) async throws(RegistrarFailure) -> RegistrationState {
        try await throughBothWindows { () async throws(RegistrarFailure) -> RegistrationState in try await registrar.reconcile() }
    }

    /// `call` (a registrar call that reconciles, such as a preference write) with the awake time advanced through every
    /// verification window (an item found registered: its bound, then the wait after one more registration; a
    /// registration the registrar made: its wait alone), so a call whose verification accepts no agent returns
    /// `notRunning(.noLiveAgent)` instead of polling on a clock nobody advances; one that is accepted at once returns
    /// before the first advance.
    func throughBothWindows(
        _ call: @escaping @Sendable () async throws(RegistrarFailure) -> RegistrationState
    ) async throws(RegistrarFailure) -> RegistrationState {
        let calling = await start("test.registrar.call", call)
        await time.advance(by: Self.bound)
        await time.advance(by: Self.registrationBound)
        return try await calling.value.get()
    }

    /// `call` started as a tracked task of the rig's time source, labelled `label`, and settled, with no time passed.
    private func start(
        _ label: String, _ call: @escaping @Sendable () async throws(RegistrarFailure) -> RegistrationState
    ) async -> Task<Result<RegistrationState, RegistrarFailure>, Never> {
        let calling = time.activity.root(label) { () async -> Result<RegistrationState, RegistrarFailure> in
            do throws(RegistrarFailure) {
                return .success(try await call())
            } catch {
                return .failure(error)
            }
        }
        await time.settle()
        return calling
    }

    /// The standing of an agent running from `path`, read from the stores now.
    func standing(of path: BundlePath) async -> StandingRead {
        await AgentStandingReader(preferences: preferences, registry: registry, own: path).read()
    }

    /// Writes an agent status row as an agent of `build` would.
    func writeStatus(build: BuildStamp, pid: Int32, instance: [UInt8], phase: AgentPhaseCode) async throws {
        try await agentStore.writeStatus(
            AgentStatus(build: build, diskBuild: build, pid: pid, instance: instance, phase: phase, authorization: .authorized))
    }
}

/// The agent access preference a rig starts with.
enum RigAgentAccess: Sendable {
    /// No row: the shipped default (`on`).
    case unwritten
    /// This value, written before the rig's components open.
    case written(AgentAccessPreference)
}

/// What the agent launchd starts at `register()` does.
enum StandInAgent: Sendable, Equatable {
    /// Reads its standing and, when wanted or serving, reports `running` or its serving phase with a new instance and a
    /// live pid.
    case runs
    /// Reports `dormant` for this reason.
    case staysDormant(AgentPhaseCode)
    /// Reports `running` with the instance already in `agent.sqlite`.
    case reusesTheOldInstance
    /// Reports `running` with a new instance, but its pid is gone.
    case dies
    /// Reports `launching` with a new instance and a live pid, and stays there until the test writes another phase.
    case launchesSlowly
    /// Reports nothing at `register()`, as an agent launchd starts late or holds for its throttle; the test writes its
    /// first report.
    case startsLate
    /// `register()` fails with this code.
    case refused(code: Int)
}

/// A fake of `ServiceManagementRegistration` that plays launchd: `register()` starts the stand-in agent, which reads the
/// stamp and its standing as the real agent does at launch.
final class LaunchdStandIn: AgentRegistration {
    /// The pid every stand-in agent reports.
    static let agentPid: Int32 = 4242
    /// A pid that is gone.
    static let deadPid: Int32 = 4343

    /// The item's status.
    private let state: Mutex<AgentRegistrationStatus>
    /// The answers `status()` gives before it reports the item's state, in order: Service Management's status can lag
    /// behind a registration made a moment before.
    private let scriptedStatus: Mutex<[AgentRegistrationStatus]>
    /// The `status()` reads so far: one per reconcile pass (step 2), besides stopping a not-wanted item.
    private let reads = Mutex(0)
    /// Whether the first `register()` waits, as a launchd slow to load the job, until `releaseRegister()`.
    private let holdsFirstRegister: Bool
    /// Ends the held `register()` (a tracked wait, which the task's cancellation also ends, as a quit would see it).
    private let registerReleased = WakeSignal()
    /// The `register()` calls that waited on the hold and are waiting now.
    private let held = Mutex(0)
    /// The calls, by name.
    private let log = Mutex<[String]>([])
    /// The stamps `register()` found, in order.
    private let stamps = Mutex<[StampReading]>([])
    /// The standings the started agents read, in order.
    private let standings = Mutex<[StandingRead]>([])
    /// What the agent does.
    private let agent: StandInAgent
    /// The root.
    private let rig: RegistrationRig

    /// A stand-in starting at `status`.
    init(
        status: AgentRegistrationStatus, agent: StandInAgent, rig: RegistrationRig, scripted: [AgentRegistrationStatus] = [],
        holdsFirstRegister: Bool = false
    ) {
        state = Mutex(status)
        scriptedStatus = Mutex(scripted)
        self.holdsFirstRegister = holdsFirstRegister
        self.agent = agent
        self.rig = rig
    }

    /// The calls so far, `status` reads left out.
    var calls: [String] {
        log.withLock { $0 }
    }

    /// The stamps `register()` found.
    var stampsAtRegister: [StampReading] {
        stamps.withLock { $0 }
    }

    /// The standings the started agents read.
    var agentStandings: [StandingRead] {
        standings.withLock { $0 }
    }

    /// The `register()` calls held now.
    var heldRegisters: Int {
        held.withLock { $0 }
    }

    /// Lets the held `register()` go on.
    func releaseRegister() {
        registerReleased.notify()
    }

    /// The `status()` reads so far.
    var statusReads: Int {
        reads.withLock { $0 }
    }

    /// The item's status, or the next scripted answer.
    func status() async -> AgentRegistrationStatus {
        reads.withLock { $0 += 1 }
        if let scripted = scriptedStatus.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) {
            return scripted
        }
        return state.withLock { $0 }
    }

    /// Records the stamp, then starts the stand-in agent from the registered copy's path.
    func register() async throws(AgentRegistrationError) {
        let first = log.withLock { log -> Bool in
            log.append("register")
            return log.filter { $0 == "register" }.count == 1
        }
        if holdsFirstRegister, first {
            held.withLock { $0 += 1 }
            await registerReleased.wait(since: 0)
            held.withLock { $0 -= 1 }
        }
        let stamp = (try? await rig.preferences.stamp()) ?? .absent
        stamps.withLock { $0.append(stamp) }
        if case .refused(let code) = agent {
            throw .failed(code: code)
        }
        state.withLock { $0 = .enabled }
        let standing = await rig.standing(of: RegistrationRig.path)
        standings.withLock { $0.append(standing) }
        await startAgent(standing)
    }

    /// Records the call; the item is gone.
    func unregister() async throws(AgentRegistrationError) {
        log.withLock { $0.append("unregister") }
        state.withLock { $0 = .notRegistered }
    }

    /// Records the call.
    func openLoginItemsSettings() async {
        log.withLock { $0.append("openLoginItemsSettings") }
    }

    /// Writes what the started agent reports.
    private func startAgent(_ standing: StandingRead) async {
        let fresh = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
        let old: [UInt8]
        if case .reported(let row) = try? await rig.agentStore.status() {
            old = row.instance
        } else {
            old = fresh
        }
        let phase: AgentPhaseCode
        switch standing {
        case .read(.wanted): phase = .running
        case .read(.serving(.noAccounts)): phase = .servingNoAccounts
        case .read(.serving(.onDemand)): phase = .servingOnDemand
        case .read(.dormant(.userTurnedOff)): phase = .dormantUserTurnedOff
        case .read(.dormant(.noAccounts)): phase = .dormantNoAccounts
        case .read(.dormant(.notTheRegisteredCopy)), .unreadable: phase = .dormantNotTheRegisteredCopy
        }
        switch agent {
        case .runs, .refused:
            try? await rig.writeStatus(build: RegistrationRig.build, pid: Self.agentPid, instance: fresh, phase: phase)
        case .staysDormant(let dormant):
            try? await rig.writeStatus(build: RegistrationRig.build, pid: Self.agentPid, instance: fresh, phase: dormant)
        case .reusesTheOldInstance:
            try? await rig.writeStatus(build: RegistrationRig.build, pid: Self.agentPid, instance: old, phase: phase)
        case .dies:
            try? await rig.writeStatus(build: RegistrationRig.build, pid: Self.deadPid, instance: fresh, phase: phase)
        case .launchesSlowly:
            try? await rig.writeStatus(build: RegistrationRig.build, pid: Self.agentPid, instance: fresh, phase: .launching)
        case .startsLate:
            break
        }
    }
}

/// The process probe: the stand-in agent's pid is this bundle's headless role, the dead pid is gone, anything else is
/// unconfirmed.
final class ScriptedProbe: HolderProbe {
    /// What `pid` is.
    func identify(pid: Int32) async -> ProbedProcess {
        switch pid {
        case LaunchdStandIn.agentPid: .headlessRole
        case LaunchdStandIn.deadPid: .notRunning
        default: .unconfirmed
        }
    }

    /// Never called by the registrar.
    func terminate(pid: Int32) async {}
}

/// Signals recorded instead of posted.
final class RecordedSignals: ProcessSignals {
    /// The posts.
    private let posts = Mutex<[ProcessSignal]>([])

    /// The posts so far.
    var posted: [ProcessSignal] {
        posts.withLock { $0 }
    }

    /// Records the post.
    func post(_ signal: ProcessSignal) {
        posts.withLock { $0.append(signal) }
    }

    /// No signals from other processes.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// Why the rig could not be set up.
enum RegistrationRigError: Error {
    /// The registry refused the account's transitions.
    case registry
}
