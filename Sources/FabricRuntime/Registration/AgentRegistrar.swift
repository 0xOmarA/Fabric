package import FabricCore
internal import FabricNotify
internal import FabricStore
internal import os

/// The app's registration state machine for the agent (PN 1.2.3), run at every app launch after `app.lock` and before
/// any ownership acquisition, and again when the preference or the account set changes.
///
/// | Step | Action |
/// |------|--------|
/// | 1 | Not wanted (agent access off, and no ownable account or background delivery not `on`, agent access 2.3): unregister an `enabled` or `requiresApproval` item; `notWanted`. |
/// | 2 | Read the stamp and the item's status. A copy whose bundle on disk holds another build (replaced while this app stays open, U-C-7) touches nothing and is `updating`: the item and its agent are the new build's. The same is asked again just before each write a pass makes (the stamp, `unregister()`, `register()`): a pass already under way when the bundle is replaced, or when another copy writes its stamp, yields there, whatever order the two copies run in. A bundle that cannot be read (a replacement half done) concludes nothing. |
/// | 3 | `notRegistered` or `notFound`: write the stamp (own build, own path), then `register()`. |
/// | 4 | `enabled` with a stamp of another build or path: write the stamp, then `unregister()` and `register()`. |
/// | 5 | `requiresApproval`: `needsApproval`. |
/// | 6 | Verify, at every launch: `agent.sqlite` shows this build, phase `running`, `servingNoAccounts` or `servingOnDemand` (never a dormant agent), an instance other than the one read before this reconcile's `register()` (during its first 10 s; after that the item's own agent, left running by `register()`, is accepted too), and a pid the process probe confirms as this bundle's headless role. After this pass's own `register()` (steps 3 and 4) the agent is waited for up to 30 s of awake time and the item is never removed: launchd may start it late or hold it for its 10 s throttle (`VerificationTiming`). An item found registered is looked for 10 s; then one more unregister-register pair, unless the agent there is healthy (this build, still launching or live, its pid confirmed), which is kept and looked for 10 s more; the pair's agent is waited for up to 30 s. None by then: `notRunning(.noLiveAgent)`. |
/// | 7 | `running`, or `serving` when only agent access wants the agent; nothing is written, so the next launch verifies again. |
///
/// Passes run one at a time: a `reconcile()` that arrives while a pass runs waits for it to end, and is answered by the
/// first pass that starts after it arrived, so the triggers of one change (the stamp's own `agentStatusChanged`, the
/// agent's report, an account change) cost one more pass, never two passes that reject and remove each other's agent.
/// A pass whose task is cancelled (the app quits) ends with `RegistrarFailure.cancelled` at its next wait: it publishes
/// nothing more and never unregisters, so a quit neither waits for launchd nor leaves a false "not running".
///
/// The stamp is written before `register()`, so the agent launchd starts reads its own path and runs; an agent of
/// another copy that reads the new stamp idles and never unregisters, so it cannot race this registration (round 3:
/// R3-NOTIFICATIONS-01, R3-INTEGRITY-09). `status` only chooses between register, re-register and approval; it never
/// stands in for a live agent (F-PN3). The probe must answer `headlessRole`: it reads the launchd-spawned role's
/// executable and arguments from the kernel (`RunningProcessProbe`), so the `kill(pid, 0)` fallback of PN 1.2.3 is
/// never needed and a pid it cannot classify is not accepted.
///
/// ```swift
/// let registrar = AgentRegistrar(registration: ServiceManagementRegistration(), preferences: preferences,
///     accounts: registry, agentStatus: agentStore, probe: RunningProcessProbe(), own: stamp, time: time)
/// let state = try await registrar.reconcile()
/// ```
package actor AgentRegistrar {
    /// The background item.
    private let registration: any AgentRegistration
    /// The preference and the stamp.
    private let preferences: DevicePreferences
    /// The account set.
    private let accounts: any RegistrarAccounts
    /// `agent.sqlite`, read only.
    private let agentStatus: AgentStatusStore
    /// Confirms the agent's pid.
    private let probe: any HolderProbe
    /// This copy: its build and its bundle path.
    private let own: RegistrationStamp
    /// Awake time: the suspending clock of the role's `TimeSource`, so verification's polls are tracked sleeps a manual
    /// source advances (backbone 3.7, CR-W13-57).
    private let awake: OpenedClock
    /// How long and how often verification looks.
    private let timing: VerificationTiming
    /// The build this copy's bundle holds on disk now.
    private let installed: any InstalledBuildReading
    /// Where every state goes.
    private let published = TrackedFanOut<RegistrationState>(buffering: .bufferingNewest(64))
    /// Whether a pass runs now.
    private var passRunning = false
    /// Notified when a pass ends, which wakes the requests waiting for their turn.
    private let passEnded = WakeSignal()
    /// The requests made so far (`reconcile()` calls); each is answered by the first pass that starts after it.
    private var requests = 0
    /// The last pass that ended: how many requests it answers (those made before it started) and its outcome.
    private var lastPass: FinishedPass?

    /// A registrar for the copy `own`, verifying on the awake time of `time`.
    package init(
        registration: any AgentRegistration, preferences: DevicePreferences, accounts: any RegistrarAccounts, agentStatus: AgentStatusStore,
        probe: any HolderProbe, own: RegistrationStamp, time: TimeSource, timing: VerificationTiming = .production,
        installed: any InstalledBuildReading = UnreplacedBundle()
    ) {
        self.installed = installed
        self.registration = registration
        self.preferences = preferences
        self.accounts = accounts
        self.agentStatus = agentStatus
        self.probe = probe
        self.own = own
        self.awake = .suspending(of: time)
        self.timing = timing
    }

    /// Every state published from now on.
    package func states() -> TrackedStream<RegistrationState> {
        published.subscribe()
    }

    /// Writes the preference (which posts `agentStatusChanged`) and reconciles.
    package func setBackgroundDelivery(_ preference: BackgroundDeliveryPreference) async throws(RegistrarFailure) -> RegistrationState {
        do {
            try await preferences.setBackgroundDelivery(preference)
        } catch {
            throw .store(error)
        }
        return try await reconcile()
    }

    /// Writes the agent access preference (which posts `agentStatusChanged`) and reconciles (agent access 2.3).
    package func setAgentAccess(_ preference: AgentAccessPreference) async throws(RegistrarFailure) -> RegistrationState {
        do {
            try await preferences.setAgentAccess(preference)
        } catch {
            throw .store(error)
        }
        return try await reconcile()
    }

    /// Runs steps 1 to 7 once, after any pass already running, and returns the state reached; when a pass that started
    /// after this call arrived has ended meanwhile, its state is the answer and no pass runs again. A call whose task is
    /// already cancelled (the app quits) ends with `cancelled` at once and starts nothing.
    package func reconcile() async throws(RegistrarFailure) -> RegistrationState {
        guard !Task.isCancelled else {
            throw .cancelled
        }
        requests += 1
        let request = requests
        while passRunning {
            let generation = passEnded.generation
            await passEnded.wait(since: generation)
            guard !Task.isCancelled else {
                throw .cancelled
            }
        }
        if let lastPass, lastPass.answers >= request {
            return try lastPass.outcome.get()
        }
        passRunning = true
        let answers = requests
        let outcome: Result<RegistrationState, RegistrarFailure>
        do {
            outcome = .success(try await pass())
        } catch {
            outcome = .failure(error)
        }
        lastPass = FinishedPass(answers: answers, outcome: outcome)
        passRunning = false
        passEnded.notify()
        return try outcome.get()
    }

    /// Steps 1 to 7, once.
    private func pass() async throws(RegistrarFailure) -> RegistrationState {
        let live: LiveStanding
        switch try await wanted() {
        case .notWanted(let reason): return await stopWanting(reason)
        case .wanted(let standing): live = standing
        }
        if case .build(let disk) = installed.installed(), disk != own.build {
            return yieldToAnotherCopy()
        }
        let stamp = try await read { () throws(StoreFailure) in try await self.preferences.stamp() }
        switch await registration.status() {
        case .notRegistered, .notFound:
            if try await yields(since: stamp) {
                return yieldToAnotherCopy()
            }
            let before = try await registerAfterStamp(replacing: .nothing)
            return try await verifyRegistration(freshAfter: before, as: live, waiting: .verifying(attempt: .first))
        case .enabled where stamp != .present(own):
            if try await yields(since: stamp) {
                return yieldToAnotherCopy()
            }
            Log.platform.notice(
                "the background part registered is \(RegistrationTakeover(stamp: stamp, own: self.own).name, privacy: .public): this copy registers its own in its place")
            let before = try await registerAfterStamp(replacing: .previousItem)
            return try await verifyRegistration(freshAfter: before, as: live, waiting: waiting(replacing: stamp))
        case .enabled:
            return try await verifyAndRetry(as: live, stamp: stamp)
        case .requiresApproval:
            return publish(.needsApproval)
        }
    }

    /// Whether this pass must leave the item alone now (U-C-7): this copy's bundle on disk holds another build (it was
    /// replaced while this app stays open), or the stamp is no longer the one the pass read (another copy registered its
    /// own meanwhile). Asked just before every write a pass makes, so an old window never puts the background part back
    /// to its own build, whichever copy started first. A bundle that cannot be read concludes nothing.
    private func yields(since stamp: StampReading) async throws(RegistrarFailure) -> Bool {
        if case .build(let disk) = installed.installed(), disk != own.build {
            return true
        }
        let now = try await read { () throws(StoreFailure) in try await self.preferences.stamp() }
        return now != stamp
    }

    /// Leaves the item and its agent to the other build or copy: `updating`, nothing written.
    private func yieldToAnotherCopy() -> RegistrationState {
        Log.platform.notice("this copy's bundle holds another build now, or another copy registered meanwhile: the background item is left to it")
        return publish(.updating)
    }

    /// Step 1's decision: `AgentStanding`'s table without the stamp (agent access 2.3), so the app wants exactly the
    /// agent its own copy would run.
    private func wanted() async throws(RegistrarFailure) -> Wanting {
        let delivery = try await read { () throws(StoreFailure) in try await self.preferences.backgroundDelivery() }
        let access = try await read { () throws(StoreFailure) in try await self.preferences.agentAccess() }
        let presence: AccountPresence
        do {
            presence = try await accounts.presence()
        } catch {
            throw .registry(error)
        }
        switch AgentStanding.unstamped(delivery: delivery, access: access, accounts: presence) {
        case .wanted: return .wanted(.delivering)
        case .serving(.noAccounts): return .wanted(.serving(.noAccounts))
        case .serving(.onDemand): return .wanted(.serving(.deliveryOff))
        case .dormant(.noAccounts): return .notWanted(.noAccounts)
        case .dormant(.userTurnedOff), .dormant(.notTheRegisteredCopy): return .notWanted(.userTurnedOff)
        }
    }

    /// Step 1's action: an item that exists is unregistered (the agent receives `SIGTERM` and exits, F-PN4).
    private func stopWanting(_ reason: NotWantedReason) async -> RegistrationState {
        switch await registration.status() {
        case .enabled, .requiresApproval:
            await unregisterLogging()
        case .notRegistered, .notFound:
            break
        }
        return publish(.notWanted(reason))
    }

    /// Steps 3 and 4: the stamp names this copy before `register()`; for step 4 the previous item is unregistered
    /// first. Returns the agent instance seen before registering, which verification must not accept.
    private func registerAfterStamp(replacing previous: PreviousItem) async throws(RegistrarFailure) -> InstanceBaseline {
        try await read { () throws(StoreFailure) in try await self.preferences.writeStamp(self.own) }
        let before = try await baseline()
        _ = publish(.registering)
        if case .previousItem = previous {
            await unregisterLogging()
        }
        do {
            try await registration.register()
        } catch {
            switch error {
            case .failed(let code): return .registerFailed(code: code)
            }
        }
        return before
    }

    /// Step 6 after this pass's own `register()`, and step 7: the item is waited for, never removed, with `waiting`
    /// published meanwhile (`updating` after replacing another build's item). Its agent is looked
    /// for during `timing.afterRegistration`; a start launchd made late or held for its throttle is merely slow, and the
    /// state stays `verifying` meanwhile, which the window and the quit question never call "not running". During the
    /// first `timing.bound` only an instance other than the one seen before `register()` is accepted; after it, any live
    /// agent of this build the probe confirms is, since an agent still running the instance seen before is the one the
    /// item already had (Service Management had loaded it while its status lagged, and `register()` left it running).
    /// None by the end is `notRunning(.noLiveAgent)`; an agent that starts later posts `agentStatusChanged`, which asks for
    /// another pass.
    private func verifyRegistration(freshAfter before: InstanceBaseline, as live: LiveStanding, waiting: RegistrationState) async throws(RegistrarFailure)
        -> RegistrationState
    {
        if case .registerFailed(let code) = before {
            return publish(.notRunning(.registerFailed(code: code)))
        }
        _ = publish(waiting)
        if case .verified(let instance) = try await verify(freshAfter: before, within: timing.bound) {
            return publish(live.state(of: instance))
        }
        if case .verified(let instance) = try await verify(freshAfter: .noRegistration, within: timing.afterRegistration - timing.bound) {
            return publish(live.state(of: instance))
        }
        return publish(.notRunning(.noLiveAgent))
    }

    /// Step 6 for an item found registered, with its one retry, and step 7: its agent is looked for during `timing.bound`;
    /// without a live one, one more unregister-register pair, unless the agent there is healthy, which is kept and looked
    /// for another `timing.bound`; the pair's agent is waited for during `timing.afterRegistration`.
    private func verifyAndRetry(as live: LiveStanding, stamp: StampReading) async throws(RegistrarFailure) -> RegistrationState {
        _ = publish(.verifying(attempt: .first))
        if case .verified(let instance) = try await verify(freshAfter: .noRegistration, within: timing.bound) {
            return publish(live.state(of: instance))
        }
        let retryBaseline: InstanceBaseline
        let window: Duration
        if try await healthyAgentRuns() {
            Log.platform.notice("the agent of this build is alive but not live yet; it is kept and verified again")
            retryBaseline = .noRegistration
            window = timing.bound
        } else {
            retryBaseline = try await baseline()
            guard !Task.isCancelled else {
                throw .cancelled
            }
            if try await yields(since: stamp) {
                return yieldToAnotherCopy()
            }
            _ = publish(.registering)
            await unregisterLogging()
            do {
                try await registration.register()
            } catch {
                switch error {
                case .failed(let code): return publish(.notRunning(.registerFailed(code: code)))
                }
            }
            window = timing.afterRegistration
        }
        _ = publish(.verifying(attempt: .second))
        if case .verified(let instance) = try await verify(freshAfter: retryBaseline, within: window) {
            return publish(live.state(of: instance))
        }
        return publish(.notRunning(.noLiveAgent))
    }

    /// Reads `agent.sqlite` until it shows a live agent of this build or `bound` of awake time passes; a cancelled wait
    /// throws `cancelled`, never `noLiveAgent`.
    private func verify(freshAfter before: InstanceBaseline, within bound: Duration) async throws(RegistrarFailure) -> Verification {
        let start = awake.elapsed()
        while true {
            let status = try await read { () throws(StoreFailure) in try await self.agentStatus.status() }
            if case .reported(let row) = status, await accepts(row, freshAfter: before) {
                return .verified(AgentInstance(pid: row.pid, build: row.build))
            }
            guard awake.elapsed() - start < bound else {
                return .noLiveAgent
            }
            do {
                try await awake.sleep(for: timing.poll)
            } catch {
                throw .cancelled
            }
        }
    }

    /// Whether `row` is a live agent of this build, running or serving, of a new instance, with a pid the probe
    /// confirms. A serving agent is accepted (agent access 2.3), so one that owns nothing does not cost every launch an
    /// unregister-register pair and a false `notRunning(.noLiveAgent)`; a dormant one never is.
    private func accepts(_ row: AgentStatusRow, freshAfter before: InstanceBaseline) async -> Bool {
        guard row.build == own.build, case .known(let phase) = row.phase, Self.isLive(phase) else {
            return false
        }
        if case .instance(let old) = before, old == row.instance {
            return false
        }
        return await probe.identify(pid: row.pid) == .headlessRole
    }

    /// Whether an agent of this build that this bundle runs is alive in `agent.sqlite` now, live or still launching, its
    /// pid confirmed by the probe: such an agent is never removed (its process would only be stopped and started again).
    private func healthyAgentRuns() async throws(RegistrarFailure) -> Bool {
        guard case .reported(let row) = try await read({ () throws(StoreFailure) in try await self.agentStatus.status() }),
            row.build == own.build, case .known(let phase) = row.phase, phase == .launching || Self.isLive(phase)
        else {
            return false
        }
        return await probe.identify(pid: row.pid) == .headlessRole
    }

    /// The state published while step 4 waits for this build's agent: `updating` when the item replaced was another
    /// build's (stamped, of another build), `verifying(.first)` when it was this build's at another path or unstamped.
    private func waiting(replacing stamp: StampReading) -> RegistrationState {
        guard case .present(let named) = stamp, named.build != own.build else {
            return .verifying(attempt: .first)
        }
        return .updating
    }

    /// Whether `phase` is one a live agent of this build reports: running or serving.
    private static func isLive(_ phase: AgentPhaseCode) -> Bool {
        switch phase {
        case .running, .servingNoAccounts, .servingOnDemand: true
        case .launching, .dormantUserTurnedOff, .dormantNoAccounts, .dormantNotTheRegisteredCopy, .stopping: false
        }
    }

    /// The instance in `agent.sqlite` now, which a verification after a registration must not accept.
    private func baseline() async throws(RegistrarFailure) -> InstanceBaseline {
        switch try await read({ () throws(StoreFailure) in try await self.agentStatus.status() }) {
        case .notReported: .anyInstance
        case .reported(let row): .instance(row.instance)
        }
    }

    /// Unregisters the item; a failure is logged and the reconcile goes on (PN 1.4 "Unregister fails": the fence and
    /// the schema check stop an old writer whatever the registration does).
    private func unregisterLogging() async {
        do {
            try await registration.unregister()
        } catch {
            switch error {
            case .failed(let code):
                Log.platform.error("unregistering the background item failed: code \(code, privacy: .public)")
            }
        }
    }

    /// Publishes `state`, logs it at notice and returns it.
    private func publish(_ state: RegistrationState) -> RegistrationState {
        Log.platform.notice("agent registration: \(state.name, privacy: .public)")
        published.publish(state)
        return state
    }

    /// Runs a store read or write, mapping its failure.
    private func read<Value: Sendable>(_ body: @Sendable () async throws(StoreFailure) -> Value) async throws(RegistrarFailure) -> Value {
        do {
            return try await body()
        } catch {
            throw .store(error)
        }
    }
}

/// Whether the agent is wanted (agent access 2.3).
private enum Wanting {
    /// Wanted, delivering or serving.
    case wanted(LiveStanding)
    /// Not wanted, for a reason.
    case notWanted(NotWantedReason)
}

/// What a wanted agent does once verified.
private enum LiveStanding {
    /// Delivers notifications (`running`).
    case delivering
    /// Serves agent access only (`serving`).
    case serving(ServingReason)

    /// The state a verified `instance` is published as.
    func state(of instance: AgentInstance) -> RegistrationState {
        switch self {
        case .delivering: .running(instance)
        case .serving(let reason): .serving(instance, reason)
        }
    }
}

/// What exists before step 3 or 4 registers.
private enum PreviousItem {
    /// No item (step 3).
    case nothing
    /// An item of another build or copy (step 4), unregistered first.
    case previousItem
}

/// The agent instance a verification must not accept.
private enum InstanceBaseline: Sendable {
    /// Nothing was registered in this reconcile: any instance of this build is accepted.
    case noRegistration
    /// No status was reported before registering: any instance is new.
    case anyInstance
    /// This instance was reported before registering.
    case instance([UInt8])
    /// `register()` threw with this code; nothing to verify.
    case registerFailed(code: Int)
}

/// A pass that ended, with the requests it answers.
private struct FinishedPass {
    /// The number of requests made before the pass started, which its outcome answers.
    let answers: Int
    /// The state it reached or why it failed.
    let outcome: Result<RegistrationState, RegistrarFailure>
}

/// What one verification attempt found.
private enum Verification {
    /// A live agent of this build.
    case verified(AgentInstance)
    /// None within the bound.
    case noLiveAgent
}

/// Whose background part step 4 replaces, as its log line names it: after an older copy took the item (opened from the
/// Desktop after this one), the next launch of this copy says that it puts its own back.
package enum RegistrationTakeover: Sendable, Equatable {
    /// No stamp names the item's copy.
    case unstamped
    /// Another build's copy at another path (an older or newer copy kept elsewhere).
    case anotherCopy
    /// Another build at this path (this bundle was replaced in place).
    case anotherBuildHere
    /// This build at another path (this bundle was moved).
    case thisBuildMoved
    /// This very copy: step 4 does not run for it.
    case thisCopy

    /// What `stamp` names, seen from the copy `own`.
    package init(stamp: StampReading, own: RegistrationStamp) {
        guard case .present(let named) = stamp else {
            self = .unstamped
            return
        }
        switch (named.build == own.build, named.path == own.path) {
        case (false, false): self = .anotherCopy
        case (false, true): self = .anotherBuildHere
        case (true, false): self = .thisBuildMoved
        case (true, true): self = .thisCopy
        }
    }

    /// The words of the log line.
    var name: String {
        switch self {
        case .unstamped: "one no stamp names"
        case .anotherCopy: "another copy's, of another build at another path"
        case .anotherBuildHere: "another build's, at this copy's path"
        case .thisBuildMoved: "this build's, at another path"
        case .thisCopy: "this copy's"
        }
    }
}
