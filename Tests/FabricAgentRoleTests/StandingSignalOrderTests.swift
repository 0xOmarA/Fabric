import FabricAgentRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestTime
import Testing

/// The headless role subscribes the signals its lifecycle re-reads its standing on before the lifecycle starts (BB
/// 2.5, PN 1.2.4, CR-W13-146 item 4): an agent serving with agent access on and no account, whose lifecycle first reads
/// the standing before a sign-in commits, hears the sign-in's `accountsChanged` even when it is posted before the
/// forwarders' tasks ran, reads the standing again and starts a runtime with no clock moved.
///
/// Each case runs the role's task group (`AgentTasks.run`) over the role's `StandingSignals`, made before it as
/// `AgentMain` makes them, and holds back every subscription made after that (`HoldingSignals`). The lifecycle's
/// first read of the standing signs the account in (`SignInDuringFirstRead`): it posts `accountsChanged` and admits the
/// held subscriptions. A subscription made in a forwarder's own task, which is where `AgentMain` made them before,
/// misses the post, and the agent stays `serving(noAccounts)` with no runtime: after the app quits nothing owns the
/// account until some later change of the account set or the agent status.
@Suite
struct StandingSignalOrderTests {
    /// The sign-in's `accountsChanged` reaches the agent through this process's signals (an episode's runtime
    /// forwarding the platform into them, or the agent's own registry) or through the platform's (another process's
    /// post while no runtime runs).
    @Test(arguments: [SignInPost.thisProcess, .anotherProcess])
    func anAccountSignedInDuringTheLifecyclesFirstStandingReadStartsARuntimeWithNoClockMoved(post: SignInPost) async {
        // Arrange
        let time = ManualTimeSource()
        let own = HoldingSignals()
        let platform = HoldingSignals()
        let standing = SignInDuringFirstRead {
            post.signals(own: own, platform: platform).post(.accountsChanged)
            own.admitHeldSubscriptions()
            platform.admitHeldSubscriptions()
        }
        let recorder = RecordingRecorder()
        let runtimes = CountingRuntimes()
        let parts = AgentLifecycleParts(
            lock: FixedLock(outcome: .acquired), recorder: recorder, standing: standing, registration: RecordingRegistration(), runtimes: runtimes,
            builds: FixedBuilds(running: LifecycleRig.running, disk: .read(LifecycleRig.running)), updateNotice: RecordedUpdateNotice(),
            time: time.timeSource)
        let events = AgentEventFeed()
        let exits = ExitLog()
        let signals = StandingSignals(own: own, platform: platform)
        own.holdNewSubscriptions()
        platform.holdNewSubscriptions()
        let startedAt = time.continuous.now

        // Act
        let running = time.activity.root("test.agent") {
            await AgentTasks.run(AgentLifecycle(parts: parts), events: events, signals: signals, beside: [], in: time.activity) { exit in
                exits.append(exit)
            }
        }
        await time.settle()
        let reads = await standing.reads
        let started = runtimes.events
        let phases = await recorder.phases
        events.send(.terminate)
        await running.value

        // Assert
        #expect(reads == 3)
        #expect(started == ["started"])
        #expect(phases == ["launching", "serving(noAccounts)", "running"])
        #expect(exits.entries == [.terminated])
        #expect(runtimes.events == ["started", "stopped", "ran"])
        #expect(time.continuous.now == startedAt)
    }
}

/// Where the sign-in's `accountsChanged` reaches the agent.
enum SignInPost: Sendable, CustomTestStringConvertible {
    /// Through this process's signals.
    case thisProcess
    /// Through the platform's.
    case anotherProcess

    /// The signals the post goes through.
    func signals(own: HoldingSignals, platform: HoldingSignals) -> HoldingSignals {
        switch self {
        case .thisProcess: own
        case .anotherProcess: platform
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        switch self {
        case .thisProcess: "thisProcess"
        case .anotherProcess: "anotherProcess"
        }
    }
}
