import FabricCore
import FabricTestTime
import Synchronization
import Testing

/// FabricTestTime's `ManualClock` and `ManualTimeSource` (backbone 3.7, docs/TESTING.md 2): `advance` wakes sleepers one
/// at a time in (deadline, registration) order across both clocks and awaits quiescence after each, `sleepMachine` moves
/// the continuous clock only, held wakeups wait for their release, and a woken task that never reaches a tracked wait is
/// named by the hang report. Every check is an exact count or sequence read after the driver returned: nothing here reads
/// or waits on real time.
struct ManualTimeSourceTests {
    /// Sleepers wake earliest deadline first; sleepers that share a deadline wake one at a time in the asked order, and
    /// the work each one hands to another tracked task is finished before the next one wakes.
    @Test(arguments: [
        OrderCase(
            order: .registration,
            journal: ["early", "early followed", "first", "first followed", "second", "second followed"]),
        OrderCase(
            order: .reverse,
            journal: ["early", "early followed", "second", "second followed", "first", "first followed"]),
    ])
    func sleepersWakeOneAtATimeInDeadlineThenOrderedRegistration(_ scenario: OrderCase) async {
        // Arrange
        let time = ManualTimeSource()
        let journal = TimeRecorder([String]())
        let readings = TimeRecorder([Duration]())
        for (index, plan) in [("first", 10), ("second", 10), ("early", 5)].enumerated() {
            Self.startSleeper(plan.0, seconds: plan.1, on: time, journal: journal, readings: readings)
            await time.continuous.sleepers(atLeast: index + 1)
        }
        await time.settle()

        // Act
        await time.advance(by: .seconds(30), order: scenario.order)

        // Assert
        #expect(journal.value == scenario.journal)
        #expect(readings.value == [.seconds(5), .seconds(10), .seconds(10)])
        #expect(time.continuous.now.offset == .seconds(30))
        #expect(time.sleeperCount == 0)
        #expect(time.activity.snapshot?.live == 0)
        #expect(time.activity.snapshot?.imbalances == 0)
    }

    /// An awake advance merges both clocks' sleepers by distance from each clock's own position, breaks a tie by
    /// registration across the clocks, and each sleeper reads its clock at exactly its deadline.
    @Test func awakeAdvanceWakesBothClocksByDistanceAndEachSleeperReadsItsDeadline() async {
        // Arrange
        let time = ManualTimeSource()
        await time.sleepMachine(for: .seconds(100))
        let journal = TimeRecorder([String]())
        let plans = [
            SleeperPlan(name: "suspending+3", clock: time.suspending, deadline: .seconds(3)),
            SleeperPlan(name: "continuous+7", clock: time.continuous, deadline: .seconds(107)),
            SleeperPlan(name: "continuous+3", clock: time.continuous, deadline: .seconds(103)),
        ]
        for (index, plan) in plans.enumerated() {
            time.activity.root(plan.name) {
                try? await plan.clock.sleep(until: ManualClock.Instant(offset: plan.deadline), tolerance: nil)
                journal.update { $0.append("\(plan.name) at \(plan.clock.now.offset)") }
            }
            await Self.untilSleepers(index + 1, on: time)
        }
        let first = time.nextDeadline

        // Act
        await time.advance(by: .seconds(10))

        // Assert
        #expect(first == ManualDeadline(on: .suspending, at: .seconds(3), after: .seconds(3)))
        #expect(
            journal.value == [
                "suspending+3 at \(Duration.seconds(3))", "continuous+3 at \(Duration.seconds(103))",
                "continuous+7 at \(Duration.seconds(107))",
            ])
        #expect(time.continuous.now.offset == .seconds(110))
        #expect(time.suspending.now.offset == .seconds(10))
        #expect(time.nextDeadline == nil)
    }

    /// Machine sleep moves only the continuous clock and wakes only its sleepers; a negative advance moves neither clock.
    @Test func sleepMachineMovesOnlyTheContinuousClockAndANegativeAdvanceMovesNothing() async {
        // Arrange
        let time = ManualTimeSource()
        let journal = TimeRecorder([String]())
        for (index, clock) in [time.continuous, time.suspending].enumerated() {
            time.activity.root("\(clock.kind)") {
                try? await clock.sleep(until: ManualClock.Instant(offset: .seconds(60)), tolerance: nil)
                journal.update { $0.append("\(clock.kind)") }
            }
            await Self.untilSleepers(index + 1, on: time)
        }

        // Act
        await time.advance(by: .seconds(-5))
        let afterNegative = time.continuous.now.offset
        await time.sleepMachine(for: .seconds(120))

        // Assert
        #expect(afterNegative == .zero)
        #expect(journal.value == ["continuous"])
        #expect(time.continuous.now.offset == .seconds(120))
        #expect(time.suspending.now.offset == .zero)
        #expect(time.sleepers.map(\.clock) == [.suspending])
        #expect(time.activity.snapshot?.parked == ["suspending"])
    }

    /// While wakeups are held, a sleeper whose deadline passes and a sleeper whose task is cancelled both stay parked;
    /// the release delivers them in the order they became due, the cancelled one throwing.
    @Test func cancellationWhileHeldThrowsOnlyWhenTheWakeupsAreReleased() async {
        // Arrange
        let time = ManualTimeSource()
        let journal = TimeRecorder([String]())
        let cancelled = time.activity.root("cancelled") {
            do {
                try await time.continuous.sleep(until: ManualClock.Instant(offset: .seconds(60)), tolerance: nil)
                journal.update { $0.append("cancelled woke") }
            } catch {
                journal.update { $0.append("cancelled threw") }
            }
        }
        await Self.untilSleepers(1, on: time)
        time.activity.root("due") {
            try? await time.continuous.sleep(until: ManualClock.Instant(offset: .seconds(30)), tolerance: nil)
            journal.update { $0.append("due woke") }
        }
        await Self.untilSleepers(2, on: time)
        time.holdWakeups()

        // Act
        await time.advance(by: .seconds(45))
        cancelled.cancel()
        await time.settle()
        let whileHeld = journal.value
        let heldCount = time.continuous.heldWakeupCount
        let parkedWhileHeld = time.sleeperCount
        await time.releaseWakeups()
        await cancelled.value

        // Assert
        #expect(whileHeld.isEmpty)
        #expect(heldCount == 2)
        #expect(parkedWhileHeld == 0)
        #expect(journal.value == ["due woke", "cancelled threw"])
        #expect(time.continuous.heldWakeupCount == 0)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// Cancelling the task of a parked sleeper ends its sleep with `CancellationError` at once, without any advance, and
    /// leaves both clocks where they were.
    @Test func cancellingAParkedSleeperThrowsCancellationErrorAndLeavesBothClocksWhereTheyWere() async {
        // Arrange
        let time = ManualTimeSource()
        let sleeper = time.activity.root("sleeper") {
            await Self.outcome {
                try await time.suspending.sleep(until: ManualClock.Instant(offset: .seconds(60)), tolerance: nil)
            }
        }
        await Self.untilSleepers(1, on: time)

        // Act
        sleeper.cancel()
        let outcome = await sleeper.value

        // Assert
        #expect(outcome == .cancelled)
        #expect(time.sleeperCount == 0)
        #expect(time.suspending.now.offset == .zero)
        #expect(time.continuous.now.offset == .zero)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// While wakeups are held, a sleeper that arrives with its deadline already passed is held with the one whose
    /// deadline the advance passed and the one whose task was cancelled; the release delivers the three in the order
    /// they became due, and from then on a wakeup, by arrival or by advance, is delivered at once again.
    @Test func heldWakeupsKeepALateArrivalUntilTheReleaseAndLaterWakeupsArriveAtOnce() async {
        // Arrange
        let time = ManualTimeSource()
        let clock = time.suspending
        let journal = TimeRecorder([String]())
        Self.startRecordedSleeper("due", until: .seconds(60), on: clock, time: time, journal: journal)
        await Self.untilSleepers(1, on: time)
        let cancelled = Self.startRecordedSleeper("cancelled", until: .seconds(600), on: clock, time: time, journal: journal)
        await Self.untilSleepers(2, on: time)
        time.holdWakeups()

        // Act
        await time.advance(by: .seconds(60))
        cancelled.cancel()
        Self.startRecordedSleeper("late", until: .seconds(30), on: clock, time: time, journal: journal)
        await time.settle()
        let whileHeld = journal.value
        let heldCount = clock.heldWakeupCount
        let parkedWhileHeld = time.sleeperCount
        await time.releaseWakeups()
        let afterRelease = journal.value
        Self.startRecordedSleeper("atNow", until: .seconds(60), on: clock, time: time, journal: journal)
        await time.settle()
        Self.startRecordedSleeper("next", until: .seconds(70), on: clock, time: time, journal: journal)
        await Self.untilSleepers(1, on: time)
        await time.advance(by: .seconds(10))

        // Assert
        #expect(whileHeld.isEmpty)
        #expect(heldCount == 3)
        #expect(parkedWhileHeld == 0)
        #expect(afterRelease == ["due woke", "cancelled cancelled", "late woke"])
        #expect(journal.value == ["due woke", "cancelled cancelled", "late woke", "atNow woke", "next woke"])
        #expect(clock.heldWakeupCount == 0)
        #expect(clock.now.offset == .seconds(70))
        #expect(time.activity.snapshot?.live == 0)
    }

    /// A deadline the clock has reached, whether passed or exactly now, returns without parking and without an
    /// advance; a negative advance of one clock moves neither: the clocks are monotonic.
    @Test func aDeadlineAtOrBeforeNowReturnsWithoutParkingAndANegativeAdvanceMovesNeitherClock() async {
        // Arrange
        let time = ManualTimeSource()
        await time.advance(by: .seconds(10))
        let journal = TimeRecorder([String]())

        // Act
        Self.startRecordedSleeper("past", until: .seconds(5), on: time.continuous, time: time, journal: journal)
        await time.settle()
        Self.startRecordedSleeper("now", until: .seconds(10), on: time.continuous, time: time, journal: journal)
        await time.settle()
        let parked = time.sleeperCount
        await time.continuous.advance(by: .seconds(-4))

        // Assert
        #expect(journal.value == ["past woke", "now woke"])
        #expect(parked == 0)
        #expect(time.continuous.now.offset == .seconds(10))
        #expect(time.suspending.now.offset == .seconds(10))
        #expect(time.activity.snapshot?.live == 0)
    }

    /// An advance that stops short of a deadline leaves its sleeper parked; the advance that reaches it wakes that
    /// sleeper and no later one, and the next deadline is then the later sleeper's.
    @Test func anAdvanceShortOfADeadlineLeavesItsSleeperParkedUntilTheClockReachesIt() async {
        // Arrange
        let time = ManualTimeSource()
        let journal = TimeRecorder([String]())
        Self.startRecordedSleeper("short", until: .seconds(30), on: time.continuous, time: time, journal: journal)
        await Self.untilSleepers(1, on: time)
        Self.startRecordedSleeper("long", until: .seconds(90), on: time.continuous, time: time, journal: journal)
        await Self.untilSleepers(2, on: time)

        // Act
        await time.advance(by: .seconds(29))
        let shortOfTheDeadline = journal.value
        let parkedShortOfTheDeadline = time.sleeperCount
        await time.advance(by: .seconds(1))
        let atTheShortDeadline = journal.value
        let nextAfterTheShort = time.nextDeadline
        await time.advance(by: .seconds(60))

        // Assert
        #expect(shortOfTheDeadline.isEmpty)
        #expect(parkedShortOfTheDeadline == 2)
        #expect(atTheShortDeadline == ["short woke"])
        #expect(nextAfterTheShort == ManualDeadline(on: .continuous, at: .seconds(90), after: .seconds(60)))
        #expect(journal.value == ["short woke", "long woke"])
        #expect(time.sleeperCount == 0)
    }

    /// Machine sleep wakes the continuous sleeper and leaves the suspending one parked at its unmoved clock; awake time
    /// afterwards moves both clocks and wakes the suspending sleeper on its own clock.
    @Test func machineSleepWakesTheContinuousSleeperAndAwakeTimeThenWakesTheSuspendingOne() async {
        // Arrange
        let time = ManualTimeSource()
        let journal = TimeRecorder([String]())
        Self.startRecordedSleeper("continuous", until: .seconds(3_600), on: time.continuous, time: time, journal: journal)
        await Self.untilSleepers(1, on: time)
        Self.startRecordedSleeper("suspending", until: .seconds(3_600), on: time.suspending, time: time, journal: journal)
        await Self.untilSleepers(2, on: time)

        // Act
        await time.sleepMachine(for: .seconds(7_200))
        let afterSleep = journal.value
        let continuousAfterSleep = time.continuous.now.offset
        let suspendingAfterSleep = time.suspending.now.offset
        let suspendingParkedAfterSleep = time.suspending.sleeperCount
        await time.advance(by: .seconds(3_600))

        // Assert
        #expect(afterSleep == ["continuous woke"])
        #expect(continuousAfterSleep == .seconds(7_200))
        #expect(suspendingAfterSleep == .zero)
        #expect(suspendingParkedAfterSleep == 1)
        #expect(journal.value == ["continuous woke", "suspending woke"])
        #expect(time.suspending.now.offset == .seconds(3_600))
        #expect(time.continuous.now.offset == .seconds(10_800))
        #expect(time.sleeperCount == 0)
    }

    /// A loop that sleeps five minutes per pass runs exactly twelve passes per simulated hour, each to completion, and
    /// leaves exactly one sleeper five minutes ahead; cancelling it leaves no sleeper and no task.
    @Test func aFiveMinuteLoopRunsExactlyTwelvePassesPerSimulatedHour() async {
        // Arrange
        let time = ManualTimeSource()
        let passes = CountWaiters()
        let clock = OpenedClock.continuous(of: time.timeSource)
        let loop = time.activity.root("poll") {
            while (try? await clock.sleep(for: .seconds(300))) != nil {
                passes.increment()
            }
        }
        await time.continuous.sleepers(atLeast: 1)

        // Act
        await time.advance(by: .seconds(3_600))
        let afterOneHour = passes.count
        await time.advance(by: .seconds(7_200))
        let afterThreeHours = passes.count
        let next = time.nextDeadline
        loop.cancel()
        await loop.value

        // Assert
        #expect(afterOneHour == 12)
        #expect(afterThreeHours == 36)
        #expect(next == ManualDeadline(on: .continuous, at: .seconds(11_100), after: .seconds(300)))
        #expect(time.sleeperCount == 0)
        #expect(time.activity.snapshot?.live == 0)
    }

    /// A woken task that parks on an untracked wait keeps `advance` waiting; the report names that task as busy without
    /// a tracked wait, the sleeper the driver woke, and the tasks parked properly.
    @Test func hangReportNamesTheWokenTaskThatNeverReachedATrackedWait() async {
        // Arrange
        let time = ManualTimeSource()
        let gate = UntrackedGate()
        let listener = time.activity.root("listener") { await WakeSignal().wait(since: 0) }
        time.activity.root("worker") {
            try? await time.continuous.sleep(until: ManualClock.Instant(offset: .seconds(300)), tolerance: nil)
            await gate.hold()
        }
        await time.continuous.sleepers(atLeast: 1)
        await time.settle()

        // Act
        let advancing = Task { await time.advance(by: .seconds(600)) }
        await gate.entered.wait()
        let report = time.report
        gate.open()
        await advancing.value
        listener.cancel()
        await listener.value

        // Assert
        #expect(report.running == ["worker"])
        #expect(report.parked == ["listener"])
        #expect(report.sleepers.isEmpty)
        guard case .waking(let woken) = report.phase else {
            Issue.record("the driver was \(report.phase), not waking the worker")
            return
        }
        #expect(woken.label == "worker")
        #expect(woken.deadline == .seconds(300))
        #expect(report.description.contains("busy without reaching a tracked wait: worker"))
        #expect(time.report.phase == .idle)
    }

    /// `sleepers(atLeast:)` is a tracked wait resumed by the sleeper that makes the count: a tracked waiter is idle until
    /// then, and runs on as soon as the n-th sleeper parks.
    @Test func sleepersAtLeastResumesTheWaiterWhenTheNthSleeperParks() async {
        // Arrange
        let time = ManualTimeSource()
        let journal = TimeRecorder([String]())
        time.activity.root("waiter") {
            let outcome = await time.continuous.sleepers(atLeast: 2)
            journal.update { $0.append("\(outcome)") }
        }
        time.activity.root("one") { try? await time.continuous.sleep(for: .seconds(1)) }
        await time.settle()
        let afterOne = journal.value

        // Act
        time.activity.root("two") { try? await time.continuous.sleep(for: .seconds(1)) }
        await time.settle()

        // Assert
        #expect(afterOne.isEmpty)
        #expect(journal.value == ["reached"])
        #expect(time.continuous.sleeperCount == 2)
        await time.advance(by: .seconds(1))
        #expect(time.activity.snapshot?.live == 0)
    }

    /// The source hands components its two clocks and its tracked activity, and a clock made on its own counts its own
    /// activity.
    @Test func timeSourceCarriesBothClocksAndTheTrackedActivity() async throws {
        // Arrange
        let time = ManualTimeSource()
        let single = ManualClock()

        // Act
        let source = time.timeSource
        await time.sleepMachine(for: .seconds(5))
        await single.advance(by: .seconds(2))

        // Assert
        #expect(try #require(source.continuous as? ManualClock).now.offset == .seconds(5))
        #expect(try #require(source.suspending as? ManualClock).now.offset == .zero)
        #expect(source.activity.snapshot == time.activity.snapshot)
        #expect(source.activity.snapshot != nil)
        #expect(single.now.offset == .seconds(2))
        #expect(single.activity.snapshot?.live == 0)
        #expect(time.continuous.continuousInstant == source.continuousNow)
    }

    /// Starts a tracked sleeper that, once woken, records its name and its clock reading and hands a follow-up to another
    /// tracked task through a wake signal.
    private static func startSleeper(
        _ name: String, seconds: Int, on time: ManualTimeSource, journal: TimeRecorder<[String]>,
        readings: TimeRecorder<[Duration]>
    ) {
        let signal = WakeSignal()
        time.activity.root("\(name).follower") {
            await signal.wait(since: 0)
            journal.update { $0.append("\(name) followed") }
        }
        time.activity.root(name) {
            try? await time.continuous.sleep(until: ManualClock.Instant(offset: .seconds(seconds)), tolerance: nil)
            journal.update { $0.append(name) }
            readings.update { $0.append(time.continuous.now.offset) }
            signal.notify()
        }
    }

    /// Starts a tracked task named `name` that sleeps on `clock` until `deadline` and records `<name> <outcome>`.
    @discardableResult
    private static func startRecordedSleeper(
        _ name: String, until deadline: Duration, on clock: ManualClock, time: ManualTimeSource,
        journal: TimeRecorder<[String]>
    ) -> Task<Void, Never> {
        time.activity.root(name) {
            let ending = await Self.outcome {
                try await clock.sleep(until: ManualClock.Instant(offset: deadline), tolerance: nil)
            }
            journal.update { $0.append("\(name) \(ending)") }
        }
    }

    /// How a sleep ended.
    private static func outcome(_ sleep: () async throws -> Void) async -> SleepOutcome {
        do {
            try await sleep()
            return .woke
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    /// Returns once `count` tasks sleep on the source's two clocks together.
    private static func untilSleepers(_ count: Int, on time: ManualTimeSource) async {
        await time.settle()
        #expect(time.sleeperCount == count)
    }
}

/// One wake order and the journal it gives.
struct OrderCase: Sendable, CustomTestStringConvertible {
    /// The order of same-deadline sleepers.
    let order: WakeOrder
    /// What the sleepers and their followers record.
    let journal: [String]

    /// The order, as the test list shows it.
    var testDescription: String {
        "\(order)"
    }
}

/// How a sleep on a manual clock ended.
private enum SleepOutcome: String, Sendable, CustomStringConvertible {
    /// It returned: its deadline came.
    case woke
    /// It threw `CancellationError`: its task was cancelled.
    case cancelled
    /// It threw another error, which a manual clock never throws.
    case failed

    /// The outcome as the journal records it.
    var description: String {
        rawValue
    }
}

/// A sleeper a test starts on one clock.
private struct SleeperPlan: Sendable {
    /// Its task's label.
    let name: String
    /// The clock it sleeps on.
    let clock: ManualClock
    /// The clock offset it sleeps until.
    let deadline: Duration
}

/// A raw (untracked) wait a test opens by hand, which tells the test when a task reached it: the task stays busy there.
private final class UntrackedGate: Sendable {
    /// Opened when a task reaches the gate, before it waits.
    let entered = EventLatch()
    /// The waiting continuation, or whether the gate opened first.
    private let state = Mutex(UntrackedGateState.closed)

    /// Waits until `open()`.
    func hold() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let openAlready = state.withLock { state -> Bool in
                guard case .closed = state else {
                    return true
                }
                state = .held(continuation)
                return false
            }
            entered.open()
            if openAlready {
                continuation.resume()
            }
        }
    }

    /// Lets the waiter go.
    func open() {
        let held = state.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state = .open }
            guard case .held(let continuation) = state else {
                return nil
            }
            return continuation
        }
        held?.resume()
    }
}

/// Where an `UntrackedGate` stands.
private enum UntrackedGateState {
    /// Nobody waits and it has not opened.
    case closed
    /// A task waits.
    case held(CheckedContinuation<Void, Never>)
    /// Opened.
    case open
}
