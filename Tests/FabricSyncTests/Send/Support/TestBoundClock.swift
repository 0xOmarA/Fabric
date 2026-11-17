import FabricCore
import FabricWork
import Synchronization

/// The bound clock of a test (`IntentWallClock`) that the test can set as a person or a machine sets the real one: its
/// continuous clock moves with a manual time source's (so the engine's timers and its judgements agree), its wall clock
/// is that source's Mac clock moved by whatever the test set, and a restart starts a new boot whose continuous clock
/// reads the time since that boot.
///
/// ```swift
/// let bound = TestBoundClock(time: time.timeSource)
/// bound.setWall(by: .seconds(86_400))                 // the clock set a day forward
/// bound.restart(on: later.timeSource, boot: [2], up: .seconds(120))
/// ```
final class TestBoundClock: Sendable {
    /// Where the clock stands.
    private struct State: Sendable {
        /// The time source whose clocks move it.
        var time: TimeSource
        /// The boot session.
        var boot: [UInt8]
        /// The continuous clock's time since boot at `origin`.
        var base: Duration
        /// `time`'s continuous instant when the boot's reading started.
        var origin: ContinuousClock.Instant
        /// How far the wall clock was set from `time`'s Mac clock.
        var wallShift: Duration
    }

    /// The state.
    private let state: Mutex<State>

    /// A clock over `time`, in the boot `boot` at `up` since boot now.
    init(time: TimeSource, boot: [UInt8] = IntentWallClock.manualBoot, up: Duration = .seconds(3_600)) {
        state = Mutex(State(time: time, boot: boot, base: up, origin: time.continuousNow, wallShift: .zero))
    }

    /// The clock as the importer and the engine read it.
    var clock: IntentWallClock {
        IntentWallClock { [self] in reading() }
    }

    /// The reading now.
    func reading() -> BoundReading {
        state.withLock { state in
            BoundReading(
                machine: BoundMachineTime(boot: state.boot, sinceBoot: state.base + state.origin.duration(to: state.time.continuousNow)),
                wall: state.time.mac.now().advanced(by: state.wallShift))
        }
    }

    /// Sets the wall clock `shift` from where it stands (negative: back), as a person setting the clock or the automatic
    /// time correction does; the continuous clock does not move.
    func setWall(by shift: Duration) {
        state.withLock { $0.wallShift += shift }
    }

    /// The machine restarted: a new boot session `boot`, whose continuous clock reads `up` now, on `time`, whose Mac clock
    /// reads the wall clock after the restart (moved by `shift`).
    func restart(on time: TimeSource, boot: [UInt8], up: Duration, wallShift shift: Duration = .zero) {
        state.withLock { state in
            state = State(time: time, boot: boot, base: up, origin: time.continuousNow, wallShift: shift)
        }
    }
}
