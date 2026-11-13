package import FabricCore
package import FabricStore

/// The headless role's one task group (PN 1.2.4): the lifecycle, a forwarder for each of its two standing signals
/// (`StandingSignals`) and the role's companions (the relay, its activation forwarder, the disk watch), each a tracked
/// child of the role's activity. `AgentMain.run` calls it once the process is composed; a test calls it with fake
/// parts, so the order of the subscriptions and the lifecycle's first read is the role's own.
///
/// ```swift
/// let signals = StandingSignals(own: process.signals, platform: process.platformSignals)
/// await AgentTasks.run(lifecycle, events: events, signals: signals, beside: companions, in: options.time.activity) { exit in
///     _exit(EXIT_SUCCESS)
/// }
/// ```
package enum AgentTasks {
    /// Runs `lifecycle` over `events`, with `signals` forwarded into them and `companions` beside it. When the lifecycle
    /// ends, `ended` gets its exit at once: the role ends the process there, since the relay and the forwarders wait on
    /// streams and timers that need not end promptly. When `ended` returns (a test), the other children are cancelled
    /// and the call returns once they ended.
    package static func run(
        _ lifecycle: AgentLifecycle, events: AgentEventFeed, signals: StandingSignals, beside companions: [AgentCompanion], in activity: Activity,
        ended: (AgentExit) -> Void
    ) async {
        await withTrackedTaskGroup(in: activity, of: AgentExit?.self) { group in
            for companion in companions {
                group.addTask(companion.label) {
                    await companion.work()
                    return nil
                }
            }
            group.addTask("agent.platformSignals") {
                await signals.forwardPlatform(to: events)
                return nil
            }
            group.addTask("agent.signals") {
                await signals.forwardOwn(to: events)
                return nil
            }
            group.addTask("agent.lifecycle") { await lifecycle.run(events.events) }
            while let finished = await group.next() {
                if let exit = finished {
                    ended(exit)
                    group.cancelAll()
                    return
                }
            }
        }
    }
}

/// The process signals the lifecycle re-reads its standing on (PN 1.2.4, backbone 2.5): this process's own, which also
/// carry the other processes' while an episode's runtime forwards the platform into them, and the platform's, the only
/// ones that reach an agent with no runtime (`serving(.noAccounts)`, `serving(.onDemand)` with nothing demanded, a
/// dormancy). `accountsChanged` and `agentStatusChanged` become `standingMayHaveChanged`.
///
/// Both are subscribed when the value is made, and the role makes it before `AgentTasks.run` starts the lifecycle. A
/// subscription receives only what is posted after it is made: made in the forwarders' own tasks, which run beside the
/// lifecycle's, it could come after the lifecycle's first read of the standing and after a sign-in that committed past
/// that read and posted `accountsChanged`. An agent serving with no account would then stay idle beside the signed-in
/// account, and once the app quit nothing would own it until some later change (CR-W13-146 item 4).
package struct StandingSignals: Sendable {
    /// This process's signals, subscribed when the value was made.
    private let own: TrackedStream<ProcessSignal>
    /// The platform's signals, subscribed when the value was made.
    private let platform: TrackedStream<ProcessSignal>

    /// Subscribes to `own` (the process's `LoopbackSignals`) and `platform` (its `DistributedProcessSignals`) now.
    package init(own: any ProcessSignals, platform: any ProcessSignals) {
        self.own = own.incoming()
        self.platform = platform.incoming()
    }

    /// Forwards this process's signals until they end or the calling task is cancelled.
    func forwardOwn(to events: AgentEventFeed) async {
        await Self.forward(own, to: events)
    }

    /// Forwards the platform's signals until they end or the calling task is cancelled.
    func forwardPlatform(to events: AgentEventFeed) async {
        await Self.forward(platform, to: events)
    }

    /// Re-reads the standing on every signal that may change it.
    private static func forward(_ signals: TrackedStream<ProcessSignal>, to events: AgentEventFeed) async {
        for await signal in signals {
            switch signal {
            case .accountsChanged, .agentStatusChanged:
                events.send(.standingMayHaveChanged)
            case .storeCommitted, .ownershipReleased, .commandsSubmitted, .yieldRequested, .activationRequested, .sealingAccessRequested,
                .logExportRequested, .agentAccessChanged, .logExportWritten, .quitRequested:
                break
            }
        }
    }
}

/// A child the role runs beside its lifecycle for as long as the lifecycle runs, under its tracked task's label.
package struct AgentCompanion: Sendable {
    /// The tracked task's label (`agent.<name>`), which a hang report shows.
    package let label: String
    /// The child's work.
    package let work: @Sendable () async -> Void

    /// A companion labelled `label` that runs `work`.
    package init(_ label: String, work: @escaping @Sendable () async -> Void) {
        self.label = label
        self.work = work
    }
}
