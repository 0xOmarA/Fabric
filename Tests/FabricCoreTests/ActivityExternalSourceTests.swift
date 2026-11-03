import FabricCore
import Synchronization
import Testing

/// `Activity.quiescent(waitingOnlyOn:)` (backbone 3.7; PN 4.4 `settle`): quiescence in which every task parked at an
/// external wait waits on one of the named sources. Absence is proven by cancelling a waiter while the state cannot
/// hold: its answer says whether it returned because the state held or because it was cancelled.
struct ActivityExternalSourceTests {
    /// A task parked at a local external wait (a Keychain lane) keeps the activity from settling on network waits only,
    /// while one parked at a network wait does not: a waiter cancelled meanwhile answers `cancelled` for the lane and
    /// `reached` once the lane is among the sources it accepts.
    @Test func localExternalWaitKeepsTheActivityFromSettlingOnNetworkWaitsOnly() async {
        // Arrange
        let activity = Activity.tracked()
        let lanes = Mutex<[TrackedResumer<Void, Never>]>([])
        let roots = ["net.exchange", "keychain.lane"].map { source in
            activity.root(source) {
                await ExternalWait.wait(on: source) { (resumer: TrackedResumer<Void, Never>) in
                    lanes.withLock { $0.append(resumer) }
                }
            }
        }
        await activity.quiescent()

        // Act
        let networkOnly = await Self.probe(activity, ["net.exchange"])
        let both = await Self.probe(activity, ["net.exchange", "keychain.lane"])
        lanes.withLock { $0 }.forEach { _ = $0.resume(returning: ()) }
        for root in roots {
            await root.value
        }

        // Assert
        #expect(networkOnly == .cancelled)
        #expect(both == .reached)
        #expect(activity.snapshot?.live == 0)
    }

    /// What `quiescent(waitingOnlyOn: sources)` answers to a waiter cancelled as it starts: `reached` when the state
    /// holds, `cancelled` when it does not.
    static func probe(_ activity: Activity, _ sources: Set<String>) async -> ActivityWaitEnd {
        let waiter = Task { await activity.quiescent(waitingOnlyOn: sources) }
        waiter.cancel()
        return await waiter.value
    }
}
