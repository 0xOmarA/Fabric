package import FabricCore
internal import Synchronization

/// A clock that moves only when a test says so (backbone 3.7, docs/TESTING.md 2): `advance(by:order:)` wakes the
/// sleepers whose deadline it passes one at a time, in deadline order, and after each wake awaits `activity.quiescent()`,
/// so everything the woken sleeper set in motion has reached its next tracked wait (or finished) before the next sleeper
/// wakes or `advance` returns. Nothing here reads, yields to or polls real time, so an hour of simulated time costs
/// microseconds and every run takes the same path.
///
/// A sleep is a tracked wait: a tracked task sleeping here is idle (`ParkToken`), and the wake counts it busy again
/// before resuming it. Each sleeper carries the label of the tracked task that sleeps (`Activity.currentLabel`), which
/// `sleepers` and the hang report name. Its readings are also `ContinuousClock` instants (a fixed anchor taken when the
/// clock is made plus its offset), so receipts, commit contexts and attention facts of one test share one timeline; only
/// offsets matter, and no test compares them with the real `ContinuousClock.now`.
///
/// `holdWakeups()` models a timer that fires late or a task the scheduler resumes late: until `releaseWakeups()`, a
/// sleeper whose deadline passes, or whose task is cancelled, stays parked, so a test reads the state of the code under
/// test in the moment after its deadline or its cancellation and before it runs on.
///
/// A clock made alone counts its own `Activity`; the clocks of a `ManualTimeSource` share the source's, so a test drives
/// both through the source.
///
/// ```swift
/// let clock = ManualClock()
/// let loop = clock.activity.root("poll") { while (try? await clock.sleep(for: .seconds(300))) != nil { pass() } }
/// await clock.sleepers(atLeast: 1)
/// await clock.advance(by: .seconds(3_600))   // exactly 12 passes, each finished before the next wake
/// ```
package final class ManualClock: ContinuousInstantClock, Sendable {
    /// A point on the clock, as the distance from where the clock started.
    package struct Instant: InstantProtocol, Hashable, Sendable {
        /// Time since the clock was created.
        package let offset: Duration

        /// The instant `offset` after the clock started.
        package init(offset: Duration) {
            self.offset = offset
        }

        /// The instant `duration` later.
        package func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        /// The duration from `self` to `other`.
        package func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        /// Orders by offset.
        package static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// The tracked tasks whose quiescence `advance` and `releaseWakeups` await after each wake.
    package let activity: Activity
    /// Which clock of a `TimeSource` this is: named in `sleepers` and in hang reports.
    package let kind: ManualClockKind
    /// The clock's position, its parked sleepers and its wakeup delivery.
    private let state = Mutex(ManualClockState())
    /// Counts parked sleepers for `sleepers(atLeast:)`.
    private let parked = CountWaiters()
    /// Orders sleepers by registration across the clocks of one source.
    private let tickets: SleepTickets
    /// Orders this clock's sleepers' arrivals against the steps that move it, with the other clock of its source.
    let steps: ClockSteps
    /// What the driver of the clock is doing, for hang reports.
    let drive: DriveLog
    /// The system instant the clock's start stands for: readings are offsets from it, never compared with real time.
    private let anchor = ContinuousClock.now

    /// A continuous clock at its starting instant with no sleepers, counting its own tracked activity.
    package convenience init() {
        self.init(kind: .continuous, activity: .tracked(), tickets: SleepTickets(), steps: ClockSteps(), drive: DriveLog())
    }

    /// A clock of `kind` whose wakes await `activity`, ordering its sleepers with `tickets` and their arrivals against
    /// its moves with `steps`.
    init(kind: ManualClockKind, activity: Activity, tickets: SleepTickets, steps: ClockSteps, drive: DriveLog) {
        self.kind = kind
        self.activity = activity
        self.tickets = tickets
        self.steps = steps
        self.drive = drive
    }

    /// The current instant.
    package var now: Instant {
        state.withLock { Instant(offset: $0.now) }
    }

    /// The current instant as a `ContinuousClock` instant: the anchor moved by the clock's offset.
    package var continuousInstant: ContinuousClock.Instant {
        anchor.advanced(by: now.offset)
    }

    /// Tests do not model timer coalescing, so the resolution is one nanosecond.
    package var minimumResolution: Duration { .nanoseconds(1) }

    /// The number of tasks parked in `sleep`; a held wakeup is no longer parked (see `heldWakeupCount`).
    package var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// The number of wakeups a hold keeps (`holdWakeups()`).
    package var heldWakeupCount: Int {
        state.withLock { $0.heldWakeupCount }
    }

    /// The parked sleepers, earliest deadline first and in registration order within a deadline.
    package var sleepers: [SleeperInfo] {
        state.withLock { $0.sleepers.sorted(by: SleeperOrder.deadlineThenTicket.precedes).map { $0.info(on: kind) } }
    }

    /// The earliest deadline a parked sleeper waits for, absent when nothing sleeps.
    package var nextDeadline: ManualDeadline? {
        state.withLock { state in
            state.sleepers.min(by: SleeperOrder.deadlineThenTicket.precedes).map {
                ManualDeadline(on: kind, at: $0.deadline, after: $0.deadline - state.now)
            }
        }
    }

    /// What `advance` or `releaseWakeups` waits for now, with the activity's busy and parked tasks and the sleepers:
    /// the report a hang guard prints when a woken task never reaches a tracked wait.
    package var report: ClockReport {
        ClockReport(phase: drive.phase, activity: activity.snapshot, sleepers: sleepers, held: heldWakeupCount)
    }

    /// Parks until the clock reaches `deadline`; returns at once when it already has. Throws `CancellationError` when the
    /// task is cancelled first, which unparks the sleeper. While wakeups are held, a sleeper that would return or throw at
    /// once waits for `releaseWakeups()` instead.
    ///
    /// The sleeper arrives between two steps of an advance, never inside one (`ClockSteps`): a step that read the
    /// sleepers before it arrived has also moved the clock, so it compares its deadline with where the clock stands.
    package func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let ticket = tickets.next()
        let label = Activity.currentLabel
        try await withTaskCancellationHandler {
            try await TrackedContinuation.wait { (resumer: TrackedResumer<Void, CancellationError>) in
                let sleeper = ParkedSleeper(ticket: ticket, deadline: deadline.offset, tolerance: tolerance, label: label, resumer: resumer)
                let arrival = steps.exclusive {
                    state.withLock { state in
                        let arrival = state.arrive(sleeper, cancelled: Task.isCancelled)
                        parked.update(to: state.sleepers.count)
                        return arrival
                    }
                }
                switch arrival {
                case .resumeNow: resumer.resume(returning: ())
                case .cancelled: resumer.resume(throwing: CancellationError())
                case .parked: break
                }
            }
        } onCancel: {
            let resumer = state.withLock { state in
                let resumer = state.cancel(ticket)
                parked.update(to: state.sleepers.count)
                return resumer
            }
            resumer?.resume(throwing: CancellationError())
        }
    }

    /// Returns `.reached` once at least `count` tasks are parked in `sleep` (at once when they already are), resumed by
    /// the sleeper that makes the count, or `.cancelled` when the calling task is cancelled first. A test moves time only
    /// after the code under test went to sleep, and code that never sleeps leaves the test parked for the runner's
    /// no-progress watchdog, never reading a count early.
    @discardableResult
    package func sleepers(atLeast count: Int) async -> CountWait {
        await parked.wait(atLeast: count)
    }

    /// Moves this clock forward by `duration` (a negative duration moves nothing: a monotonic clock never runs
    /// backwards). Each sleeper whose deadline it passes wakes on its own, earliest deadline first and in `order` within
    /// a deadline, with the clock reading exactly that deadline, and `activity` is quiescent before the clock first
    /// moves, before the next sleeper wakes and before this returns. Call it from an untracked task (the test): a
    /// tracked caller is busy itself.
    package func advance(by duration: Duration, order: WakeOrder = .registration) async {
        await ClockStepper(clocks: [self], activity: activity, drive: drive, order: order).advance(by: duration)
    }

    /// Holds every wakeup from now on, by deadline or by cancellation, until `releaseWakeups()`: the sleepers stay parked
    /// though the clock moves past them or their tasks are cancelled, as a late timer or a late scheduler leaves them.
    package func holdWakeups() {
        state.withLock { $0.holdWakeups() }
    }

    /// Ends a hold: the sleepers it kept wake one at a time in the order they became due (a cancelled one throws
    /// `CancellationError`), each followed by quiescence, and later wakeups are delivered at once again.
    package func releaseWakeups() async {
        let held = state.withLock { $0.releaseWakeups() }
        for wakeup in held {
            drive.enter(.releasing(wakeup.sleeper.info(on: kind)))
            wakeup.deliver()
            await activity.quiescent()
        }
        drive.enter(.idle)
    }

    /// The parked sleeper that wakes next within `limit` of now, in `order` within a deadline. A step reads it inside
    /// `ClockSteps.step(over:within:choosing:)`, which moves the clock in the same exclusive section.
    func nextDue(within limit: Duration, order: WakeOrder) -> DueSleeper? {
        state.withLock { state in
            state.sleepers.filter { $0.deadline - state.now <= limit }.min(by: order.sleeperOrder.precedes).map {
                DueSleeper(clock: self, ticket: $0.ticket, distance: $0.deadline - state.now)
            }
        }
    }

    /// Moves the position without waking anyone: the stepper wakes the due sleepers one by one. Only
    /// `ClockSteps.step(over:within:choosing:)` calls it.
    fileprivate func move(by duration: Duration) {
        state.withLock { $0.now += max(duration, .zero) }
    }

    /// Wakes the sleeper of `ticket` (or keeps its wakeup while held) and returns what it woke; absent when its task was
    /// cancelled in between. The driver's phase names the sleeper before it resumes, so a hang report read once the woken
    /// task runs always names it.
    func wake(_ ticket: Int) -> SleeperInfo? {
        let woken = state.withLock { state in
            let woken = state.wake(ticket)
            parked.update(to: state.sleepers.count)
            return woken
        }
        switch woken {
        case .none:
            return nil
        case .some(.resume(let sleeper)):
            drive.enter(.waking(sleeper.info(on: kind)))
            sleeper.resumer.resume(returning: ())
            return sleeper.info(on: kind)
        case .some(.held(let sleeper)):
            return sleeper.info(on: kind)
        }
    }
}

/// One of the two clocks of a `TimeSource`.
package enum ManualClockKind: Sendable, Hashable {
    /// The clock that counts machine sleep: deadlines, backoff, observation windows.
    case continuous
    /// The clock that stops while the machine sleeps: awake-time staleness.
    case suspending
}

/// In which order sleepers that share a deadline wake (backbone 3.7). Deadlines always wake earliest first; one wake at a
/// time pins one interleaving, and `.reverse` lets a test show that an outcome does not depend on it.
package enum WakeOrder: Sendable, Hashable {
    /// The sleeper that started sleeping first wakes first.
    case registration
    /// The sleeper that started sleeping last wakes first.
    case reverse

    /// The sleeper order this wake order compares with.
    var sleeperOrder: SleeperOrder {
        switch self {
        case .registration: .deadlineThenTicket
        case .reverse: .deadlineThenReverseTicket
        }
    }
}

/// A parked sleeper as tests and hang reports see it.
package struct SleeperInfo: Sendable, Hashable, CustomStringConvertible {
    /// The clock it sleeps on.
    package let clock: ManualClockKind
    /// The clock offset it wakes at.
    package let deadline: Duration
    /// How late it may wake, as the sleeper asked; nil for the clock's default. A manual clock wakes it at its deadline
    /// whatever it asked, so a test reads what a system clock would be allowed.
    package let tolerance: Duration?
    /// The label of the tracked task that sleeps; absent for an untracked task.
    package let label: String?
    /// Its place in registration order among the sleepers of its source.
    package let ticket: Int

    /// `label@deadline on clock`, for hang reports.
    package var description: String {
        "\(label ?? "untracked task")@\(deadline) on \(clock)"
    }
}

/// The earliest deadline of a clock: where it is and how far the clock has to move to reach it.
package struct ManualDeadline: Sendable, Hashable {
    /// The clock the sleeper waits on.
    package let clock: ManualClockKind
    /// The clock offset of the deadline.
    package let at: Duration
    /// How far the clock must move to reach it: the exact `advance` a test makes to wake it.
    package let after: Duration

    /// The deadline `at` on the clock `kind`, `after` from the clock's position: tests compare `nextDeadline` with one.
    package init(on kind: ManualClockKind, at: Duration, after: Duration) {
        clock = kind
        self.at = at
        self.after = after
    }
}

/// Hands out the registration tickets of the sleepers of one source, so same-deadline sleepers on both clocks wake in
/// one registration order.
final class SleepTickets: Sendable {
    /// The last ticket handed out.
    private let last = Atomic<Int>(0)

    /// A counter at zero.
    init() {}

    /// The next ticket.
    func next() -> Int {
        last.add(1, ordering: .relaxed).newValue
    }
}

/// The order of a source's clock moves against its sleepers' arrivals (backbone 3.7), shared by the clocks of one
/// source.
///
/// An advance is a series of steps, each of which reads the due sleepers and moves the clocks. Were the reading and the
/// move apart, a task still running could park a sleeper in between whose deadline the move then passes: the sleeper
/// would stay parked behind the clock, and the next advance would wake it at once and count its negative distance as
/// time still to move. So a step reads and moves inside `exclusive`, over the steps of every clock it moves, and a
/// sleeper arrives inside it: a sleeper arrives before a step reads, or after the step moved and against the clock's
/// new position (at once when its deadline is passed). A parked sleeper's deadline is therefore always ahead of its
/// clock.
final class ClockSteps: Sendable {
    /// Held by a step and by an arrival.
    private let gate = Mutex(())
    /// What runs before each step, set by a test of the stepper.
    private let probe = Mutex<StepProbe?>(nil)

    /// Steps no arrival has interleaved with yet.
    init() {}

    /// Runs `body` while no sleeper of these clocks arrives and no step moves them.
    func exclusive<Result: Sendable>(_ body: () -> Result) -> Result {
        gate.withLock { _ in body() }
    }

    /// Sets what runs before each step of an advance of these clocks, after the step before it ended (nothing, by
    /// default): a test of the stepper parks sleepers there, in the gap between two steps, which is the only gap a
    /// sleeper can arrive in.
    func probe(_ probe: StepProbe?) {
        self.probe.withLock { $0 = probe }
    }

    /// Runs the probe of every distinct source of `clocks`, if one is set.
    static func probe(_ clocks: [ManualClock]) async {
        for steps in distinct(clocks) {
            if let probe = steps.probe.withLock({ $0 }) {
                await probe()
            }
        }
    }

    /// One step of an advance of `clocks` by at most `limit`: inside the exclusive section of every source of `clocks`,
    /// `choosing` reads the sleeper to wake next (absent when none is due within `limit`), and every clock moves to its
    /// deadline, or by `limit` when none is due. The move is never negative and never more than `limit`, so an advance
    /// moves exactly its duration over its steps.
    static func step(over clocks: [ManualClock], within limit: Duration, choosing: () -> DueSleeper?) -> ClockStep {
        exclusive(distinct(clocks)[...]) {
            let due = choosing()
            let distance = min(max(due?.distance ?? limit, .zero), limit)
            clocks.forEach { $0.move(by: distance) }
            return ClockStep(moved: distance, due: due)
        }
    }

    /// Runs `body` inside the exclusive sections of `steps`, entered in the order given.
    private static func exclusive<Result: Sendable>(_ steps: ArraySlice<ClockSteps>, _ body: () -> Result) -> Result {
        guard let first = steps.first else {
            return body()
        }
        return first.exclusive { exclusive(steps.dropFirst(), body) }
    }

    /// The sources of `clocks`, each once, in one order for every caller, so two steps over the same sources enter
    /// their sections alike.
    private static func distinct(_ clocks: [ManualClock]) -> [ClockSteps] {
        var seen = Set<ObjectIdentifier>()
        return clocks.map(\.steps).filter { seen.insert(ObjectIdentifier($0)).inserted }.sorted { ObjectIdentifier($0) < ObjectIdentifier($1) }
    }
}

/// What a test runs before each step of an advance (`ClockSteps.probe(_:)`).
typealias StepProbe = @Sendable () async -> Void

/// What one step of an advance did.
struct ClockStep: Sendable {
    /// How far every clock moved: zero or more, at most what was left of the advance.
    let moved: Duration
    /// The sleeper whose deadline the clocks now read, to wake; absent when none was due and the clocks moved the rest
    /// of the way.
    let due: DueSleeper?
}

/// The next sleeper to wake on a clock, with the distance the clock has to move to reach it.
struct DueSleeper: Sendable {
    /// The clock it sleeps on.
    let clock: ManualClock
    /// Its registration ticket.
    let ticket: Int
    /// How far its clock has to move.
    let distance: Duration
}

/// Orders sleepers by deadline, then by ticket one way or the other.
enum SleeperOrder {
    /// Earliest deadline, then earliest registration.
    case deadlineThenTicket
    /// Earliest deadline, then latest registration.
    case deadlineThenReverseTicket

    /// Whether `lhs` wakes before `rhs`.
    func precedes(_ lhs: ParkedSleeper, _ rhs: ParkedSleeper) -> Bool {
        precedes(lhsKey: SleeperKey(deadline: lhs.deadline, ticket: lhs.ticket), rhsKey: SleeperKey(deadline: rhs.deadline, ticket: rhs.ticket))
    }

    /// Whether the due sleeper `lhs` wakes before `rhs`, on whichever clocks.
    func precedes(_ lhs: DueSleeper, _ rhs: DueSleeper) -> Bool {
        precedes(lhsKey: SleeperKey(deadline: lhs.distance, ticket: lhs.ticket), rhsKey: SleeperKey(deadline: rhs.distance, ticket: rhs.ticket))
    }

    /// Compares two keys.
    private func precedes(lhsKey: SleeperKey, rhsKey: SleeperKey) -> Bool {
        if lhsKey.deadline != rhsKey.deadline {
            return lhsKey.deadline < rhsKey.deadline
        }
        switch self {
        case .deadlineThenTicket: return lhsKey.ticket < rhsKey.ticket
        case .deadlineThenReverseTicket: return lhsKey.ticket > rhsKey.ticket
        }
    }
}

/// What a sleeper is ordered by.
private struct SleeperKey {
    /// Its deadline, or its distance from now across clocks.
    let deadline: Duration
    /// Its registration ticket.
    let ticket: Int
}

/// A task parked until a deadline.
struct ParkedSleeper {
    /// Its registration order.
    let ticket: Int
    /// The clock offset it wakes at.
    let deadline: Duration
    /// How late it may wake, as the sleeper asked (a manual clock wakes it at its deadline).
    let tolerance: Duration?
    /// The label of the tracked task that sleeps.
    let label: String?
    /// Ends its sleep; counts its task busy before resuming it.
    let resumer: TrackedResumer<Void, CancellationError>

    /// The sleeper as tests see it.
    func info(on clock: ManualClockKind) -> SleeperInfo {
        SleeperInfo(clock: clock, deadline: deadline, tolerance: tolerance, label: label, ticket: ticket)
    }
}

/// The mutable part of a `ManualClock`, guarded by its lock.
private struct ManualClockState {
    /// The clock's position.
    var now: Duration = .zero
    /// Parked sleepers.
    private(set) var sleepers: [ParkedSleeper] = []
    /// Whether wakeups are delivered at once or kept for `releaseWakeups()`.
    private var delivery = WakeupDelivery.immediate

    /// The number of wakeups held.
    var heldWakeupCount: Int {
        switch delivery {
        case .immediate: 0
        case .held(let held): held.count
        }
    }

    /// Decides what a sleeper arriving now does, parking it when it must wait.
    mutating func arrive(_ sleeper: ParkedSleeper, cancelled: Bool) -> SleeperArrival {
        let cause: WakeupCause
        if cancelled {
            cause = .cancellation
        } else if sleeper.deadline <= now {
            cause = .deadline
        } else {
            sleepers.append(sleeper)
            return .parked
        }
        switch delivery {
        case .immediate:
            switch cause {
            case .deadline: return .resumeNow
            case .cancellation: return .cancelled
            }
        case .held(let held):
            delivery = .held(held + [HeldWakeup(sleeper: sleeper, cause: cause)])
            return .parked
        }
    }

    /// Removes the parked sleeper of a cancelled task and returns its resumer, which is absent when it was already woken
    /// or when wakeups are held (then it is kept, to throw on release).
    mutating func cancel(_ ticket: Int) -> TrackedResumer<Void, CancellationError>? {
        guard let index = sleepers.firstIndex(where: { $0.ticket == ticket }) else {
            return nil
        }
        let sleeper = sleepers.remove(at: index)
        switch delivery {
        case .immediate:
            return sleeper.resumer
        case .held(let held):
            delivery = .held(held + [HeldWakeup(sleeper: sleeper, cause: .cancellation)])
            return nil
        }
    }

    /// Removes the sleeper of `ticket` because its deadline came: to resume now, or kept while wakeups are held.
    mutating func wake(_ ticket: Int) -> Woken? {
        guard let index = sleepers.firstIndex(where: { $0.ticket == ticket }) else {
            return nil
        }
        let sleeper = sleepers.remove(at: index)
        switch delivery {
        case .immediate:
            return .resume(sleeper)
        case .held(let held):
            delivery = .held(held + [HeldWakeup(sleeper: sleeper, cause: .deadline)])
            return .held(sleeper)
        }
    }

    /// Starts holding wakeups; a hold already in place keeps what it holds.
    mutating func holdWakeups() {
        guard case .immediate = delivery else {
            return
        }
        delivery = .held([])
    }

    /// Ends the hold and returns what it kept, oldest first.
    mutating func releaseWakeups() -> [HeldWakeup] {
        defer { delivery = .immediate }
        switch delivery {
        case .immediate: return []
        case .held(let held): return held
        }
    }
}

/// What a deadline did to a sleeper.
private enum Woken {
    /// Resume it now.
    case resume(ParkedSleeper)
    /// Wakeups are held: it stays parked until the release.
    case held(ParkedSleeper)
}

/// How a `ManualClock` delivers its sleepers' wakeups.
private enum WakeupDelivery {
    /// As they happen.
    case immediate
    /// Kept, oldest first, until the test releases them.
    case held([HeldWakeup])
}

/// A wakeup a hold kept.
private struct HeldWakeup {
    /// The sleeper to resume.
    let sleeper: ParkedSleeper
    /// Whether it returns or throws when released.
    let cause: WakeupCause

    /// Resumes the sleeper as its cause says.
    func deliver() {
        switch cause {
        case .deadline: sleeper.resumer.resume(returning: ())
        case .cancellation: sleeper.resumer.resume(throwing: CancellationError())
        }
    }
}

/// Why a sleeper wakes.
private enum WakeupCause {
    /// The clock reached its deadline: it returns.
    case deadline
    /// Its task was cancelled: it throws `CancellationError`.
    case cancellation
}

/// What a sleeper arriving at the clock does.
private enum SleeperArrival {
    /// Its deadline has passed.
    case resumeNow
    /// Its task was cancelled before it parked.
    case cancelled
    /// It waits for `advance` (or, while wakeups are held, for `releaseWakeups()`).
    case parked
}
