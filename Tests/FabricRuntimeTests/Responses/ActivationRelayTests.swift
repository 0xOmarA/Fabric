import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Synchronization
import Testing

/// The headless role's activation relay (PN 1.8.7) on the injected clock.
@Suite(.scratchDirectory)
struct ActivationRelayTests {
    /// PN 1.8.7 step 4: a relayed click appends its request, posts `activationRequested` and launches the UI role
    /// naming the request; the request is kept for exactly 30 s of awake time after it was appended and deleted at that
    /// instant. Meanwhile the relay's run is parked on the relay's own clock, a tracked wait of the time's activity
    /// however the relay was built, so every settle returns and no sleeper is left once the request is gone.
    @Test func relayedRequestIsDeletedExactlyThirtySecondsOfAwakeTimeAfterItWasAppended() async throws {
        // Arrange
        let time = ManualTimeSource()
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "relay")), profile: .host)
        let signals = RecordedSignals()
        let launcher = RecordedLaunches()
        let relay = ActivationRelay(store: store, signals: signals, launcher: launcher, time: time.timeSource)
        let running = time.activity.root("activationRelay.test") { await relay.run() }
        await time.settle()

        // Act
        await relay.relay(.url(ActivationURL(.healthFix(.agent))))
        await time.settle()
        let appended = try await store.activations(after: ActivationSequence(value: 0))
        await time.advance(by: ActivationRelay.retention - .milliseconds(1))
        let justBefore = try await store.activations(after: ActivationSequence(value: 0))
        await time.advance(by: .milliseconds(1))
        let after = try await store.activations(after: ActivationSequence(value: 0))
        let sleepersLeft = time.sleeperCount
        running.cancel()
        await running.value

        // Assert
        #expect(appended.map(\.url) == [ActivationURL(.healthFix(.agent)).text])
        #expect(launcher.launches == appended.map { ActivationLaunch.request($0.seq) })
        #expect(signals.posted == [.activationRequested])
        #expect(justBefore == appended)
        #expect(after.isEmpty)
        #expect(sleepersLeft == 0)
    }
}

/// Launches recorded instead of made.
final class RecordedLaunches: FreshInstanceLauncher {
    /// The launches so far.
    private let recorded = Mutex<[ActivationLaunch]>([])

    /// The launches so far, oldest first.
    var launches: [ActivationLaunch] {
        recorded.withLock { $0 }
    }

    /// Records the launch and reports it made.
    func openFreshInstance(_ activation: ActivationLaunch) async -> LaunchOutcome {
        recorded.withLock { $0.append(activation) }
        return .launched
    }
}
