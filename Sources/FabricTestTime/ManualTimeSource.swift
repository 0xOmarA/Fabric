package import FabricCore
internal import Synchronization

/// The two clocks of a `TimeSource` and the tracked activity they share, driven by a test (backbone 3.7,
/// docs/TESTING.md 2).
///
/// The continuous clock counts machine sleep and the suspending clock does not, and every deadline in Fabric picks one
/// of them on purpose. `advance(by:order:)` is time the machine spent running, so both clocks move; `sleepMachine(for:)`
/// is time it spent asleep, so only the continuous clock moves. Either way the sleepers whose deadlines are passed wake
/// one at a time, in (deadline, registration) order across both clocks, each followed by `activity.quiescent()`: when
/// the call returns, every tracked task has reached a tracked wait or finished. Local wall-clock jumps are not modelled
/// because no decision reads the wall clock (Law 14).
///
/// A test builds one source, passes `timeSource` to everything it composes, calls `settle()` after an outside stimulus
/// (a scripted answer, a commit), and moves time only through the source. A loop parked on an untracked primitive keeps
/// its task busy, so `advance` and `settle` never return; that hang repeats on every run, and `report` names the busy
/// task and what the driver waited for.
///
/// ```swift
/// let time = ManualTimeSource()
/// let deadlines = Deadlines(time: time.timeSource)
/// await time.continuous.sleepers(atLeast: 1)
/// await time.advance(by: .seconds(30))
/// await time.sleepMachine(for: .seconds(90))
/// ```
package final class ManualTimeSource: Sendable {
    /// The continuous clock: moves on awake time and on machine sleep.
    package let continuous: ManualClock
    /// The suspending clock: moves on awake time only.
    package let suspending: ManualClock
    /// The tracked tasks of everything composed over `timeSource`.
    package let activity: Activity
    /// The Mac's wall clock: `macStart` moved by the continuous clock, so every copy of `timeSource` reads the same.
    package let mac: MacClock
    /// What the driver is doing, shared with both clocks.
    private let drive: DriveLog
    /// The order of both clocks' moves against their sleepers' arrivals.
    let steps: ClockSteps

    /// Both clocks at their starting instants over a fresh tracked activity, the Mac's clock reading `macStart` there
    /// (`MacClock.reference`, the memory homeserver's start, unless a test sets the Mac apart from the server).
    package init(macStart: ServerInstant = MacClock.reference) {
        let activity = Activity.tracked()
        let tickets = SleepTickets()
        let steps = ClockSteps()
        let drive = DriveLog()
        self.activity = activity
        self.drive = drive
        self.steps = steps
        let continuous = ManualClock(kind: .continuous, activity: activity, tickets: tickets, steps: steps, drive: drive)
        self.continuous = continuous
        suspending = ManualClock(kind: .suspending, activity: activity, tickets: tickets, steps: steps, drive: drive)
        mac = MacClock { macStart.advanced(by: continuous.now.offset) }
    }

    /// The clocks in the shape components take them, with the activity `advance` and `settle` await.
    package var timeSource: TimeSource {
        TimeSource(continuous: continuous, suspending: suspending, activity: activity, mac: mac)
    }

    /// The tasks parked on either clock now.
    package var sleeperCount: Int {
        continuous.sleeperCount + suspending.sleeperCount
    }

    /// The parked sleepers of both clocks, in the order an awake advance would wake them.
    package var sleepers: [SleeperInfo] {
        reading().sleepers
    }

    /// The deadline an awake advance reaches first (the earlier registration when both clocks are as far from a
    /// deadline), absent when nothing sleeps: `after` is the exact advance that wakes it, measured from the position the
    /// sleepers were ordered from.
    package var nextDeadline: ManualDeadline? {
        let reading = reading()
        return reading.sleepers.first.map { first in
            ManualDeadline(on: first.clock, at: first.deadline, after: first.deadline - reading.positions.offset(of: first.clock))
        }
    }

    /// Both clocks' positions and their parked sleepers in wake order, read between two steps of an advance, so the
    /// positions are the ones the sleepers were parked against.
    private func reading() -> (positions: DistanceReading, sleepers: [SleeperInfo]) {
        steps.exclusive {
            let now = DistanceReading(continuous: continuous.now.offset, suspending: suspending.now.offset)
            let ordered = (continuous.sleepers + suspending.sleepers).sorted { lhs, rhs in
                let lhsDistance = lhs.deadline - now.offset(of: lhs.clock)
                let rhsDistance = rhs.deadline - now.offset(of: rhs.clock)
                return lhsDistance == rhsDistance ? lhs.ticket < rhs.ticket : lhsDistance < rhsDistance
            }
            return (now, ordered)
        }
    }

    /// What the driver waits for now, the busy and parked tracked tasks and the sleepers: the hang report.
    package var report: ClockReport {
        ClockReport(
            phase: drive.phase, activity: activity.snapshot, sleepers: sleepers,
            held: continuous.heldWakeupCount + suspending.heldWakeupCount)
    }

    /// The clock of `kind`.
    package func clock(of kind: ManualClockKind) -> ManualClock {
        switch kind {
        case .continuous: continuous
        case .suspending: suspending
        }
    }

    /// Time the machine spent running: once every tracked task reached a tracked wait or finished, both clocks move by
    /// `duration` (a negative duration moves nothing), waking their sleepers one at a time in deadline order across both
    /// clocks, `order` within a deadline, each followed by quiescence. Call it from an untracked task (the test).
    package func advance(by duration: Duration, order: WakeOrder = .registration) async {
        await ClockStepper(clocks: [continuous, suspending], activity: activity, drive: drive, order: order)
            .advance(by: duration)
    }

    /// Time the machine spent asleep: only the continuous clock moves, so awake-time staleness stays put while deadlines
    /// and observation windows see the gap. Its sleepers wake as `advance` wakes them.
    package func sleepMachine(for duration: Duration, order: WakeOrder = .registration) async {
        await ClockStepper(clocks: [continuous], activity: activity, drive: drive, order: order).advance(by: duration)
    }

    /// Returns once every tracked task has reached a tracked wait or finished: call it after an outside stimulus (a
    /// scripted response answered, a commit written) and before asserting an absence.
    package func settle() async {
        drive.enter(.settling)
        await activity.quiescent()
        drive.enter(.idle)
    }

    /// Holds every wakeup of both clocks until `releaseWakeups()` (see `ManualClock.holdWakeups()`).
    package func holdWakeups() {
        continuous.holdWakeups()
        suspending.holdWakeups()
    }

    /// Ends the hold of both clocks: the continuous clock's kept wakeups first, then the suspending clock's, each in the
    /// order they became due and each followed by quiescence.
    package func releaseWakeups() async {
        await continuous.releaseWakeups()
        await suspending.releaseWakeups()
    }
}

/// The two clocks' positions, read once.
private struct DistanceReading {
    /// The continuous clock's offset.
    let continuous: Duration
    /// The suspending clock's offset.
    let suspending: Duration

    /// The offset of `clock`.
    func offset(of clock: ManualClockKind) -> Duration {
        switch clock {
        case .continuous: continuous
        case .suspending: suspending
        }
    }
}

/// Moves a set of clocks together and wakes their due sleepers one at a time (backbone 3.7):
///
/// ```
/// await quiescence
/// while some sleeper is due within what is left of the advance:
///     move every clock to the earliest such deadline; wake that one sleeper; await quiescence
/// move every clock the rest of the way; await quiescence
/// ```
///
/// A sleeper registered by a woken task with a deadline inside the advance wakes in the same call, in its turn, so an
/// hour of a five-minute loop is exactly twelve passes.
///
/// Every step starts at quiescence, the first one too: work a test set in motion before the advance (a stimulus it did
/// not settle) reaches its tracked waits, and parks the sleepers it parks, while the clocks still read the time it
/// started at, never at whatever point of the advance its thread happened to run. Each step reads the due sleepers and
/// moves the clocks in one exclusive section (`ClockSteps`), so a sleeper that arrives from outside the tracked tasks
/// meanwhile is never passed.
struct ClockStepper {
    /// The clocks that move: both for awake time, the continuous one for machine sleep.
    let clocks: [ManualClock]
    /// What quiescence is awaited on.
    let activity: Activity
    /// Where the stepper states what it waits for.
    let drive: DriveLog
    /// The order of same-deadline sleepers.
    let order: WakeOrder

    /// Moves the clocks by `duration`.
    func advance(by duration: Duration) async {
        var remaining = max(duration, .zero)
        drive.enter(.settling)
        await activity.quiescent()
        while true {
            await ClockSteps.probe(clocks)
            let step = ClockSteps.step(over: clocks, within: remaining) {
                clocks.compactMap { $0.nextDue(within: remaining, order: order) }.min(by: order.sleeperOrder.precedes)
            }
            remaining -= step.moved
            guard let due = step.due else {
                break
            }
            if due.clock.wake(due.ticket) != nil {
                await activity.quiescent()
            }
        }
        drive.enter(.settling)
        await activity.quiescent()
        drive.enter(.idle)
    }
}

/// What the driver of a set of manual clocks is doing (hang reports).
package enum DrivePhase: Sendable, Hashable, CustomStringConvertible {
    /// Nothing: no advance, release or settle is in progress.
    case idle
    /// Woke this sleeper and waits for quiescence.
    case waking(SleeperInfo)
    /// Released this held wakeup and waits for quiescence.
    case releasing(SleeperInfo)
    /// Waits for quiescence after moving the clocks or after an outside stimulus.
    case settling

    /// One line for a hang report.
    package var description: String {
        switch self {
        case .idle: "idle"
        case .waking(let sleeper): "waiting for quiescence after waking \(sleeper)"
        case .releasing(let sleeper): "waiting for quiescence after releasing \(sleeper)"
        case .settling: "waiting for quiescence"
        }
    }
}

/// Where a driver states its phase, shared by the clocks of a source.
final class DriveLog: Sendable {
    /// The phase now.
    private let current = Mutex(DrivePhase.idle)

    /// An idle driver.
    init() {}

    /// The phase now.
    var phase: DrivePhase {
        current.withLock { $0 }
    }

    /// States the phase, before the wait it names starts.
    func enter(_ phase: DrivePhase) {
        current.withLock { $0 = phase }
    }
}

/// The state of a manual clock's driver and of its activity (backbone 3.7): printed when `advance` or `settle` does not
/// return, it names the tasks that are busy without having reached a tracked wait (the missing tracked wait), what the
/// driver woke last and every sleeper.
package struct ClockReport: Sendable, Equatable, CustomStringConvertible {
    /// What the driver waits for.
    package let phase: DrivePhase
    /// Tracked tasks that have not reached a tracked wait, oldest first: the suspects of a hang.
    package let running: [String]
    /// Tracked tasks parked at a tracked wait, oldest first.
    package let parked: [String]
    /// Sources of the external waits pending.
    package let external: [String]
    /// Parked sleepers, in wake order.
    package let sleepers: [SleeperInfo]
    /// Wakeups held by `holdWakeups()`.
    package let held: Int

    /// A report from the driver phase, the activity's snapshot (none for an untracked activity), the sleepers and the
    /// held wakeups.
    init(phase: DrivePhase, activity: ActivitySnapshot?, sleepers: [SleeperInfo], held: Int) {
        self.phase = phase
        running = activity?.running ?? []
        parked = activity?.parked ?? []
        external = activity?.external ?? []
        self.sleepers = sleepers
        self.held = held
    }

    /// The report as lines a hang guard prints.
    package var description: String {
        [
            "manual clock: \(phase)",
            "busy without reaching a tracked wait: \(Self.list(running))",
            "parked at tracked waits: \(Self.list(parked))",
            "external waits: \(Self.list(external))",
            "sleepers: \(Self.list(sleepers.map(\.description)))",
            "held wakeups: \(held)",
        ].joined(separator: "\n")
    }

    /// Items joined by commas, or `none`.
    private static func list(_ items: [String]) -> String {
        items.isEmpty ? "none" : items.joined(separator: ", ")
    }
}
