import FabricCore
import FabricTestTime

/// The scene's one clock is a `ManualTimeSource` (docs/TESTING.md 2, "Clock"): the process, its custodian, its window's
/// instant clock and the scene's own commits all read it, and its activity counts every tracked task of the composition
/// (the runtime's loops and the window's model tasks), so `advance` returns once the woken work has reached its next wait.
///
/// A test that drives a delay of the process (sync's backoff after a refused `/sync`, a typing pause) settles the scene
/// until that code went to sleep (`AppScene.waitForSleeper(ahead:)`, which fails at rest when the delay never comes),
/// then moves the clock by exactly the delay:
///
/// ```swift
/// let clock = ManualTimeSource()
/// let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
/// await open.scene.waitForSleeper(ahead: .seconds(2))
/// await clock.advance(by: .seconds(2))
/// ```
extension ManualTimeSource {
    /// Whether a sleeper is parked now whose deadline lies exactly `lead` after its clock's current instant.
    func hasSleeper(ahead lead: Duration) -> Bool {
        sleepers.contains { aheadOfItsClock($0) == lead }
    }

    /// How far ahead of its clock's current instant the earliest sleeper of the tracked task labelled `label` is due;
    /// none while no such sleeper is parked.
    func lead(ofSleeperLabelled label: String) -> Duration? {
        sleepers.first { $0.label == label }.map(aheadOfItsClock)
    }

    /// How far ahead of its clock's current instant `sleeper` is due.
    private func aheadOfItsClock(_ sleeper: SleeperInfo) -> Duration {
        sleeper.deadline - clock(of: sleeper.clock).now.offset
    }
}
