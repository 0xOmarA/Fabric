import FabricCore
import FabricTestTime

/// The scene's one clock is a `ManualTimeSource` (docs/TESTING.md 2, "Clock"): the process, its custodian, its window's
/// instant clock and the scene's own commits all read it, and its activity counts every tracked task of the composition
/// (the runtime's loops and the window's model tasks), so `advance` returns once the woken work has reached its next wait.
///
/// A test that drives a delay of the process (sync's backoff after a refused `/sync`, a typing pause) waits until that
/// code went to sleep, then moves the clock by exactly the delay:
///
/// ```swift
/// let clock = ManualTimeSource()
/// let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
/// await clock.waitForSleeper(ahead: .seconds(2))
/// await clock.advance(by: .seconds(2))
/// ```
extension ManualTimeSource {
    /// Returns once a sleeper is parked whose deadline lies exactly `lead` after its clock's current instant, or the
    /// calling task is cancelled. Each delay of the code under test is a sleeper of its own lead (sync's first backoff
    /// with fixed jitter is one 2 s ahead), so a test advances only after that code went to sleep. It waits for the
    /// composition to settle and then for each further sleeper to park, never for time to pass.
    func waitForSleeper(ahead lead: Duration) async {
        await settle()
        while !Task.isCancelled {
            let parked = sleepers
            if parked.contains(where: { aheadOfItsClock($0) == lead }) {
                return
            }
            let continuousCount = continuous.sleeperCount
            let suspendingCount = suspending.sleeperCount
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.continuous.sleepers(atLeast: continuousCount + 1) }
                group.addTask { await self.suspending.sleepers(atLeast: suspendingCount + 1) }
                await group.next()
                group.cancelAll()
            }
            await settle()
        }
    }

    /// Whether a sleeper is parked now whose deadline lies exactly `lead` after its clock's current instant.
    func hasSleeper(ahead lead: Duration) -> Bool {
        sleepers.contains { aheadOfItsClock($0) == lead }
    }

    /// How far ahead of its clock's current instant `sleeper` is due.
    private func aheadOfItsClock(_ sleeper: SleeperInfo) -> Duration {
        sleeper.deadline - clock(of: sleeper.clock).now.offset
    }
}
