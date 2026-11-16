package import FabricCore
package import FabricNotify
package import FabricRuntime

/// What the agent's lifecycle is driven by (PN 1.2.4): the production parts of `AgentProcess`, or a test's fakes, so the
/// phase machine is the same code in the bundled role and in its unit tests.
package struct AgentLifecycleParts: Sendable {
    /// `agent.lock`.
    package let lock: any AgentInstanceLock
    /// Writes each phase to `agent.sqlite`.
    package let recorder: any AgentPhaseRecorder
    /// Reads the preferences, the account set and the registration stamp.
    package let standing: any AgentStandingSource
    /// The agent's own job, unregistered only when background delivery is not wanted.
    package let registration: any AgentRegistration
    /// Builds one running episode's runtime.
    package let runtimes: any AgentRuntimeFactory
    /// The running build and the build on disk.
    package let builds: any AgentBuildSource
    /// The notice an agent that stops for an update leaves behind, and its withdrawal by the next agent (PN 1.4).
    package let updateNotice: any UpdateNoticing
    /// The role's clocks (`AgentLaunchOptions.time`): the startup phases are bounded on them, and the lifecycle's
    /// children are tracked in their activity.
    package let time: TimeSource

    /// Parts from their pieces.
    package init(
        lock: any AgentInstanceLock, recorder: any AgentPhaseRecorder, standing: any AgentStandingSource, registration: any AgentRegistration,
        runtimes: any AgentRuntimeFactory, builds: any AgentBuildSource, updateNotice: any UpdateNoticing, time: TimeSource
    ) {
        self.updateNotice = updateNotice
        self.lock = lock
        self.recorder = recorder
        self.standing = standing
        self.registration = registration
        self.runtimes = runtimes
        self.builds = builds
        self.time = time
    }
}

/// The agent singleton's lock (`agent.lock`, PN 1.2.4).
package protocol AgentInstanceLock: Sendable {
    /// Takes the lock without waiting; it stays held for the life of the process.
    func take() async -> InstanceLockOutcome
}

/// Writes the agent's phase into `agent_status` (PN 1.10.2) and logs it at notice.
package protocol AgentPhaseRecorder: Sendable {
    /// Records `phase`; a failure is logged and the agent continues (PN 1.13: status faults continue with defaults).
    func record(_ phase: AgentPhase) async -> StatusOutcome
    /// Records the build found on disk (`agent_status.disk_build_id`).
    func recordDiskBuild(_ build: BuildStamp) async
}

/// Builds the runtime of one running episode: a new `ProcessRuntime` each time the agent leaves dormancy, because a
/// runtime that quit never runs again.
package protocol AgentRuntimeFactory: Sendable {
    /// A runtime ready to run.
    func start() async throws(AgentStartFailure) -> any AgentRuntimeHandle
}

/// One running episode's runtime.
package protocol AgentRuntimeHandle: Sendable {
    /// Applies the standing's ownership plan (agent access 2.4): which accounts the episode may own and how it posts.
    func apply(_ plan: OwnershipPlan) async
    /// Runs until `stop()` was called and every lease ended.
    func run() async
    /// Yields every account like a `SIGTERM` stop (`YieldReason.terminating`) and makes `run()` return.
    func stop() async
}

/// The running build and the build of the bundle on disk (PN 1.4).
package protocol AgentBuildSource: Sendable {
    /// The build this process was launched from.
    var running: BuildStamp { get }
    /// The build the bundle on disk holds now.
    func onDisk() -> DiskBuildReading
}

/// The build on disk as read.
package enum DiskBuildReading: Sendable, Equatable {
    /// The disk's `FabricBuildID`.
    case read(BuildStamp)
    /// `Contents/Info.plist` is missing or unreadable now (an update in progress replaces it); nothing changes until a
    /// later read succeeds.
    case unreadable
}

/// Why a running episode could not be built.
package enum AgentStartFailure: Error, Sendable, Equatable {
    /// The runtime's composition failed (`CompositionFailure`), named for the log.
    case composition(String)
}

/// What wakes the lifecycle.
package enum AgentEvent: Sendable, Equatable {
    /// `accountsChanged` or `agentStatusChanged`: the preferences, the account set or the stamp may have changed.
    case standingMayHaveChanged
    /// The accounts agent work demands changed (agent access 2.4, `AccessDemand`).
    case demandChanged(Set<AccountKey>)
    /// The bundle's `Info.plist` on disk changed (an update may be installed).
    case diskChanged
    /// The runtime's 5-minute safety pass ran: the build on disk is read again, which finds what the vnode watch cannot
    /// hear (a bundle moved aside or swapped by rename, a plist missing past the watch's wait; PN 1.4).
    case safetyPassRan
    /// `SIGTERM`, or the composition's `stop()`.
    case terminate
}

/// How the lifecycle ended; the process exits 0 in every case (launchd's `KeepAlive` restarts it when it should).
package enum AgentExit: Sendable, Equatable {
    /// Another instance holds `agent.lock` (a stray manual start), or the lock failed.
    case duplicateInstance
    /// Stopped after `SIGTERM`.
    case terminated
    /// Stopped because the bundle on disk holds another build (`restartOnUpdate`, PN 1.4): launchd starts the new one.
    case updated
}
