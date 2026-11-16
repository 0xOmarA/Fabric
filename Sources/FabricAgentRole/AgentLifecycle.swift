package import FabricCore
internal import FabricNotify
package import FabricRuntime
internal import os

/// The headless role's phase machine (PN 1.2.4, 1.13; agent access 2.3, 2.4): `launching` (`agent.lock`; a second
/// instance exits 0), the status row (bounded at 1 s), then the plans of `ServingStanding`, re-read on every
/// `accountsChanged` and `agentStatusChanged` and on every change of the accounts agent work demands, until `SIGTERM`
/// or an update on disk stops it.
///
/// | Plan | Phase | Episode |
/// |------|-------|---------|
/// | `own(.everyOwnable, .standard)` | `running` | a runtime runs (started if none runs) and owns every ownable account |
/// | `own(.only(demanded), .silent)` | `serving(.onDemand)` | a runtime runs and owns only the demanded accounts, posting nothing for the ledger |
/// | `idle(.noDemand)` | `serving(.onDemand)` | the runtime stops; nothing is owned or synced |
/// | `idle(.noAccounts)` | `serving(.noAccounts)` | the runtime stops; nothing is owned |
/// | `idle(.notTheRegisteredCopy)` | `dormant(.notTheRegisteredCopy)` | the runtime stops; the job is never touched |
/// | `stop(reason)` | `dormant(reason)` | the runtime stops and the agent unregisters its own job |
/// | unreadable standing | unchanged | unchanged |
///
/// A running episode moves between `own` plans without restarting: the runtime's coordinator acquires an account
/// when it joins the scope and yields one that leaves it or whose posting changes (`ProcessRuntime.apply`). An
/// account stays owned 120 s after its demand ends; the lifecycle wakes for that on its clock.
///
/// Entering `dormant(.userTurnedOff)` or `dormant(.noAccounts)` unregisters the agent's own job (launchd ends the
/// process before the call returns, F-PN24; a refused call leaves it dormant without exiting, so `KeepAlive` never
/// restarts it in a loop). `dormant(.notTheRegisteredCopy)` idles and never unregisters: the job's label is shared by
/// every copy of the channel, and only the registered copy's app replaces it (PN 1.2.3 step 4). An unreadable registry
/// changes nothing, so a transient failure never removes the job. A dormant or idle agent owns no account, so nothing
/// syncs or posts against the user's choice (round 2: R2-NOTIFICATIONS-11).
///
/// `SIGTERM` moves to `stopping`: the runtime yields every account like a quit (owner engines stop at the next commit
/// boundary, writers close and release `owner.lock`), and `run` returns; the role then calls `_exit(0)`, at most 5 s
/// after the signal (backbone 3.3). A build on disk other than the running one (PN 1.4, `restartOnUpdate`, the primary
/// branch of F-PN22) stops the same way and returns `updated`, so launchd starts the new executable. The disk is read on
/// every change the vnode watch hears and after every safety pass of the running episode's runtime, which needs no
/// wakeup of its own and finds the updates the watch cannot hear (a bundle swapped by rename).
///
/// Events are handled one at a time, in order, so a test that feeds the stream sees every transition deterministically.
///
/// ```swift
/// let lifecycle = AgentLifecycle(parts: parts)
/// let exit = await lifecycle.run(events)
/// _exit(0)
/// ```
package actor AgentLifecycle {
    /// What the machine is driven by.
    private let parts: AgentLifecycleParts
    /// Standing, demand and the owned set.
    private let serving: ServingStanding
    /// The phase last recorded.
    private var phase = AgentPhase.launching
    /// The plan the standing reported last.
    private var planned = PlannedEpisode.none
    /// The generation of the last linger timer armed, so a timer that fires after being replaced is ignored.
    private var timerGeneration = 0

    /// A lifecycle over `parts`.
    package init(parts: AgentLifecycleParts) {
        self.parts = parts
        serving = ServingStanding(source: parts.standing, time: parts.time)
    }

    /// Runs the startup phases, then handles `events` until a stop; returns how the agent ended. The startup bounds run
    /// on the parts' clocks, and the episode's runtime, the linger timer and a self-unregistration run as tracked
    /// children of their activity, so a test on a manual clock sees them reach their waits.
    package func run(_ events: TrackedStream<AgentEvent>) async -> AgentExit {
        let machine = StartupMachine(time: parts.time, progress: AgentStartupProgress())
        let startup = AgentStartup(parts: parts)
        if case .exitDuplicate = await machine.runAgent(startup) {
            return .duplicateInstance
        }
        await parts.updateNotice.withdraw()
        let pair = TrackedStream<LifecycleInput>.makeStream()
        let inbox = pair.stream
        let sink = pair.continuation
        return await withTrackedTaskGroup(in: parts.time.activity, of: LifecycleChild.self) { group in
            group.addTask("agent.events") {
                for await event in events {
                    sink.yield(.event(event))
                }
                sink.finish()
                return .eventsEnded
            }
            var episode = Episode.notStarted
            var timer = LingerTimer.none
            episode = await apply(await serving.apply(.reread), to: episode, in: &group)
            for await input in inbox {
                let update: PlanUpdate
                switch input {
                case .event(.standingMayHaveChanged):
                    update = await serving.apply(.reread)
                case .event(.demandChanged(let accounts)):
                    update = await serving.apply(.demand(accounts))
                case .lingerElapsed(let generation):
                    guard case .armed(let armed, _) = timer, armed == generation else {
                        continue
                    }
                    timer = .none
                    update = await serving.apply(.lingerElapsed)
                case .event(.diskChanged), .event(.safetyPassRan):
                    if case .updated = await checkDisk() {
                        if delivers {
                            await parts.updateNotice.schedule()
                        }
                        await stop(episode, in: &group)
                        return .updated
                    }
                    continue
                case .event(.terminate):
                    await stop(episode, in: &group)
                    return .terminated
                }
                episode = await apply(update, to: episode, in: &group)
                timer = await arm(timer, sink: sink, in: &group)
            }
            await stop(episode, in: &group)
            return .terminated
        }
    }

    /// The phase last recorded.
    package var currentPhase: AgentPhase {
        phase
    }

    /// Whether the agent delivers notifications now: an episode of the standard posting profile (PN 1.4's update notice
    /// is only for an agent whose stop leaves notifications missing).
    private var delivers: Bool {
        guard case .plan(.own(let plan)) = planned, case .standard = plan.posting else {
            return false
        }
        return true
    }

    /// Moves `episode` to the plan `update` reports; an unchanged `own` plan whose runtime could not be built is tried
    /// again.
    private func apply(_ update: PlanUpdate, to episode: Episode, in group: inout TrackedTaskGroup<LifecycleChild>) async -> Episode {
        let plan: ServingPlan
        switch (update, planned) {
        case (.changed(let next), _):
            plan = next
            planned = .plan(next)
        case (.unchanged, .plan(.own(let ownership))):
            if case .running = episode {
                return episode
            }
            return await own(ownership, from: episode, in: &group)
        case (.unchanged, _):
            return episode
        }
        switch plan {
        case .own(let ownership):
            return await own(ownership, from: episode, in: &group)
        case .idle(let reason):
            await stopRuntime(episode, in: &group)
            await record(Self.phase(idling: reason))
            return .idle
        case .stop(let reason):
            await stopRuntime(episode, in: &group)
            return await enterDormant(reason, in: &group)
        }
    }

    /// Runs an episode under `ownership`: the running one takes the new plan, otherwise a new runtime starts with it.
    private func own(_ ownership: OwnershipPlan, from episode: Episode, in group: inout TrackedTaskGroup<LifecycleChild>) async -> Episode {
        if case .running(let handle) = episode {
            await handle.apply(ownership)
            await record(Self.phase(owning: ownership))
            return episode
        }
        let handle: any AgentRuntimeHandle
        do {
            handle = try await parts.runtimes.start()
        } catch {
            Log.launch.fault("the agent runtime could not be composed: \(cases: error)")
            return episode
        }
        await handle.apply(ownership)
        await record(Self.phase(owning: ownership))
        group.addTask("agent.episode") {
            await handle.run()
            return .runtimeEnded
        }
        return .running(handle)
    }

    /// Arms the linger timer for the standing's next release, replacing an armed timer whose deadline differs.
    private func arm(
        _ timer: LingerTimer, sink: TrackedStream<LifecycleInput>.Continuation, in group: inout TrackedTaskGroup<LifecycleChild>
    ) async -> LingerTimer {
        guard case .at(let deadline) = await serving.releaseDeadline else {
            return .none
        }
        if case .armed(_, let armed) = timer, armed == deadline {
            return timer
        }
        timerGeneration += 1
        let generation = timerGeneration
        let serving = serving
        group.addTask("agent.linger") {
            do {
                try await serving.sleep(until: deadline)
            } catch {
                return .timerEnded
            }
            sink.yield(.lingerElapsed(generation))
            return .timerEnded
        }
        return .armed(generation, deadline)
    }

    /// The phase of an episode owning under `ownership`.
    private static func phase(owning ownership: OwnershipPlan) -> AgentPhase {
        switch ownership.posting {
        case .standard: .running
        case .silent: .serving(.onDemand)
        }
    }

    /// The phase of an idle agent.
    private static func phase(idling reason: StandingReason) -> AgentPhase {
        switch reason {
        case .notTheRegisteredCopy: .dormant(.notTheRegisteredCopy)
        case .noAccounts: .serving(.noAccounts)
        case .noDemand: .serving(.onDemand)
        }
    }

    /// Records `dormant(reason)` and, when neither delivery nor agent access is wanted, unregisters the agent's own job
    /// in a child task, so a call that neither returns nor ends the process never holds the lifecycle.
    private func enterDormant(_ reason: DormantReason, in group: inout TrackedTaskGroup<LifecycleChild>) async -> Episode {
        await record(.dormant(reason))
        if case .unregister = AgentStanding.unregisters(reason) {
            let registration = parts.registration
            group.addTask("agent.unregister") {
                do throws(AgentRegistrationError) {
                    try await registration.unregister()
                } catch {
                    switch error {
                    case .failed(let code):
                        Log.launch.error("the dormant agent could not unregister its job: code \(code, privacy: .public); it stays dormant")
                    }
                }
                return .unregisterEnded
            }
        }
        return .idle
    }

    /// Stops the episode's runtime, if one runs, and waits until it ended.
    private func stopRuntime(_ episode: Episode, in group: inout TrackedTaskGroup<LifecycleChild>) async {
        guard case .running(let handle) = episode else {
            return
        }
        await handle.stop()
        while let child = await group.next() {
            if case .runtimeEnded = child {
                return
            }
        }
    }

    /// The final stop: `stopping`, then the runtime yields every account.
    private func stop(_ episode: Episode, in group: inout TrackedTaskGroup<LifecycleChild>) async {
        await record(.stopping)
        await stopRuntime(episode, in: &group)
        group.cancelAll()
    }

    /// Reads the build on disk, records it, and says whether it differs from the running build.
    private func checkDisk() async -> DiskCheck {
        switch parts.builds.onDisk() {
        case .unreadable:
            return .unchanged
        case .read(let build):
            await parts.recorder.recordDiskBuild(build)
            guard build != parts.builds.running else {
                return .unchanged
            }
            Log.launch.notice("an update is installed on disk; the agent stops so launchd starts the new build")
            return .updated
        }
    }

    /// Records and logs `next`, unless it is the phase already recorded.
    private func record(_ next: AgentPhase) async {
        guard next != phase else {
            return
        }
        phase = next
        Log.launch.notice("agent phase \(next.name, privacy: .public)")
        if case .failed(let failure) = await parts.recorder.record(next) {
            Log.launch.fault("agent status not written: \(cases: failure)")
        }
    }
}

/// The startup steps of the runtime's `StartupMachine`, over the lifecycle's parts.
struct AgentStartup: AgentStartupSteps {
    /// The parts.
    let parts: AgentLifecycleParts

    /// Takes `agent.lock` without waiting.
    func takeAgentLock() async -> InstanceLockOutcome {
        await parts.lock.take()
    }

    /// Writes the status row in phase `launching`.
    func writeStatus() async -> StatusOutcome {
        Log.launch.notice("agent phase launching")
        return await parts.recorder.record(.launching)
    }

    /// Reads the standing; the lifecycle reads it again before acting, so an unreadable registry reads here as a
    /// dormancy the lifecycle never acts on.
    func readWanted() async -> WantedOutcome {
        switch await parts.standing.read() {
        case .read(let outcome): outcome
        case .unreadable: .dormant(.noAccounts)
        }
    }
}

/// Startup progress goes to the log only: the agent has no window.
struct AgentStartupProgress: StartupProgressSink {
    /// Logs the phase.
    func entered(_ phase: StartupPhase) async {
        Log.launch.info("agent startup phase \(phase.name, privacy: .public)")
    }

    /// Logs the timeout.
    func timedOut(_ phase: StartupPhase) async {
        Log.launch.error("agent startup phase \(phase.name, privacy: .public) exceeded its bound")
    }

    /// The agent never reaches an app milestone.
    func reached(_ milestone: StartupMilestone) async {}
}

/// The lifecycle's running episode.
private enum Episode: Sendable {
    /// Nothing ran yet, or the runtime could not be built.
    case notStarted
    /// Idle, dormant or serving without a runtime.
    case idle
    /// A runtime runs.
    case running(any AgentRuntimeHandle)
}

/// The plan the lifecycle follows.
private enum PlannedEpisode: Sendable {
    /// No plan yet.
    case none
    /// This plan.
    case plan(ServingPlan)
}

/// What the lifecycle's loop handles, in order.
private enum LifecycleInput: Sendable {
    /// An event from the role.
    case event(AgentEvent)
    /// The linger timer of this generation fired.
    case lingerElapsed(Int)
}

/// The linger timer the lifecycle armed.
private enum LingerTimer: Sendable {
    /// None is armed.
    case none
    /// One is armed, of this generation, for this deadline.
    case armed(Int, ClockReading)
}

/// How a child of the lifecycle's group ended.
package enum LifecycleChild: Sendable {
    /// An episode's runtime returned.
    case runtimeEnded
    /// A self-unregistration returned (it was refused; a granted one ends the process first).
    case unregisterEnded
    /// The role's event stream ended.
    case eventsEnded
    /// A linger timer fired or was cancelled.
    case timerEnded
}

/// What a disk check found.
private enum DiskCheck {
    /// The disk holds the running build, or cannot be read now.
    case unchanged
    /// The disk holds another build.
    case updated
}
