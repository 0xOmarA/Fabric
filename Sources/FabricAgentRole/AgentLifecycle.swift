package import FabricCore
internal import FabricNotify
package import FabricRuntime
internal import os

/// The headless role's phase machine (PN 1.2.4, 1.13): `launching` (`agent.lock`; a second instance exits 0), the
/// status row (bounded at 1 s), then `running` or `dormant(reason)`, re-read on every `accountsChanged` and
/// `agentStatusChanged`, until `SIGTERM` or an update on disk stops it.
///
/// | Standing read | Running | Dormant |
/// |---------------|---------|---------|
/// | wanted | stays | a new runtime starts (`running`) |
/// | dormant(reason) | the runtime stops, then `dormant(reason)` | `dormant(reason)` |
/// | unreadable | stays | stays |
///
/// Entering `dormant(.userTurnedOff)` or `dormant(.noAccounts)` unregisters the agent's own job (launchd ends the
/// process before the call returns, F-PN24; a refused call leaves it dormant without exiting, so `KeepAlive` never
/// restarts it in a loop). `dormant(.notTheRegisteredCopy)` idles and never unregisters: the job's label is shared by
/// every copy of the channel, and only the registered copy's app replaces it (PN 1.2.3 step 4). An unreadable registry
/// changes nothing, so a transient failure never removes the job. A dormant agent owns no account, so nothing syncs or
/// posts against the user's choice (round 2: R2-NOTIFICATIONS-11).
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
    /// The phase last recorded.
    private var phase = AgentPhase.launching

    /// A lifecycle over `parts`.
    package init(parts: AgentLifecycleParts) {
        self.parts = parts
    }

    /// Runs the startup phases, then handles `events` until a stop; returns how the agent ended. The startup bounds run
    /// on the parts' clocks, and the episode's runtime and a self-unregistration run as tracked children of their
    /// activity, so a test on a manual clock sees them reach their waits.
    package func run(_ events: TrackedStream<AgentEvent>) async -> AgentExit {
        let machine = StartupMachine(time: parts.time, progress: AgentStartupProgress())
        let startup = AgentStartup(parts: parts)
        if case .exitDuplicate = await machine.runAgent(startup) {
            return .duplicateInstance
        }
        return await withTrackedTaskGroup(in: parts.time.activity, of: LifecycleChild.self) { group in
            var episode = Episode.notStarted
            episode = await apply(await parts.standing.read(), to: episode, in: &group)
            for await event in events {
                switch event {
                case .standingMayHaveChanged:
                    episode = await apply(await parts.standing.read(), to: episode, in: &group)
                case .diskChanged, .safetyPassRan:
                    if case .updated = await checkDisk() {
                        await stop(episode, in: &group)
                        return .updated
                    }
                case .terminate:
                    await stop(episode, in: &group)
                    return .terminated
                }
            }
            await stop(episode, in: &group)
            return .terminated
        }
    }

    /// The phase last recorded.
    package var currentPhase: AgentPhase {
        phase
    }

    /// Moves `episode` to what `read` asks for.
    private func apply(_ read: StandingRead, to episode: Episode, in group: inout TrackedTaskGroup<LifecycleChild>) async -> Episode {
        switch (read, episode) {
        case (.unreadable, _):
            Log.launch.error("the agent's standing could not be read; nothing changes")
            return episode
        case (.read(.wanted), .running):
            return episode
        case (.read(.wanted), .notStarted), (.read(.wanted), .dormant):
            return await startRunning(in: &group, otherwise: episode)
        case (.read(.dormant(let reason)), .running):
            await stopRuntime(episode, in: &group)
            return await enterDormant(reason, in: &group)
        case (.read(.dormant(let reason)), .dormant(let current)) where reason == current:
            return episode
        case (.read(.dormant(let reason)), .notStarted), (.read(.dormant(let reason)), .dormant):
            return await enterDormant(reason, in: &group)
        }
    }

    /// Builds a runtime and runs it as a child; a runtime that cannot be built leaves `episode` as it was.
    private func startRunning(in group: inout TrackedTaskGroup<LifecycleChild>, otherwise episode: Episode) async -> Episode {
        let handle: any AgentRuntimeHandle
        do {
            handle = try await parts.runtimes.start()
        } catch {
            Log.launch.fault("the agent runtime could not be composed: \(String(describing: error), privacy: .public)")
            return episode
        }
        await record(.running)
        group.addTask("agent.episode") {
            await handle.run()
            return .runtimeEnded
        }
        return .running(handle)
    }

    /// Records `dormant(reason)` and, when delivery is not wanted, unregisters the agent's own job in a child task, so
    /// a call that neither returns nor ends the process never holds the lifecycle.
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
        return .dormant(reason)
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

    /// Records and logs `next`.
    private func record(_ next: AgentPhase) async {
        phase = next
        Log.launch.notice("agent phase \(next.name, privacy: .public)")
        if case .failed(let failure) = await parts.recorder.record(next) {
            Log.launch.fault("agent status not written: \(String(describing: failure), privacy: .public)")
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
    /// Dormant for a reason.
    case dormant(DormantReason)
    /// A runtime runs.
    case running(any AgentRuntimeHandle)
}

/// How a child of the lifecycle's group ended.
package enum LifecycleChild: Sendable {
    /// An episode's runtime returned.
    case runtimeEnded
    /// A self-unregistration returned (it was refused; a granted one ends the process first).
    case unregisterEnded
}

/// What a disk check found.
private enum DiskCheck {
    /// The disk holds the running build, or cannot be read now.
    case unchanged
    /// The disk holds another build.
    case updated
}
