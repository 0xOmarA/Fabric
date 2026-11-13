import FabricCore
import FabricTestTime
import Testing

/// FabricTestTime's `ManualTimeline` (backbone 3.7, docs/TESTING.md 2 "Processes"): several manual sources moved as one
/// timeline wake their sleepers one at a time in one deadline order, with every moving clock at the woken deadline, a
/// tie going by source order (reversed under `.reverse`), and the caller's settle before the first step and after each
/// wake. Every check is an
/// exact sequence or reading taken after the advance returned: nothing here reads or waits on real time.
struct ManualTimelineTests {
    /// Sleepers on three sources wake earliest deadline first across all of them, and when each resumes every source's
    /// clocks read its deadline, so no source's work runs at an instant another source has not reached; the caller's
    /// settle runs before the first step, after each of the four wakes and once at the end.
    @Test func sleepersOfSeveralSourcesWakeInOneDeadlineOrderWithEveryClockAtTheWokenDeadline() async {
        // Arrange
        let sources = TimelineSources()
        let journal = TimeRecorder([String]())
        let settles = TimeRecorder(0)
        let plans = [("a", 30), ("b", 10), ("s", 20), ("a", 5)]
        for (index, plan) in plans.enumerated() {
            let source = sources.named(plan.0)
            Self.startSleeper("\(plan.0)\(plan.1)", seconds: plan.1, on: source.continuous, in: source, journal: journal) {
                sources.readings
            }
            await source.continuous.sleepers(atLeast: plans[...index].filter { $0.0 == plan.0 }.count)
        }
        await sources.settle()

        // Act
        await ManualTimeline.advance(sources.moves(.awake), by: .seconds(40), order: .registration) { () async in
            await sources.settle()
            settles.update { $0 += 1 }
        }

        // Assert
        #expect(
            journal.value == [
                "a5 at a=5s b=5s s=5s", "b10 at a=10s b=10s s=10s", "s20 at a=20s b=20s s=20s", "a30 at a=30s b=30s s=30s",
            ])
        #expect(settles.value == 6)
        #expect(sources.readings == "a=40s b=40s s=40s")
        #expect(sources.all.allSatisfy { $0.suspending.now.offset == .seconds(40) })
        #expect(sources.all.map(\.sleeperCount) == [0, 0, 0])
    }

    /// Sleepers that share a deadline on different sources wake in the order the sources are listed, and within one
    /// source in registration order; `.reverse` turns both around.
    @Test(arguments: [
        TimelineOrderCase(order: .registration, journal: ["a-first", "a-second", "b", "s"]),
        TimelineOrderCase(order: .reverse, journal: ["s", "b", "a-second", "a-first"]),
    ])
    func sameDeadlineSleepersWakeBySourceOrderThenRegistration(_ scenario: TimelineOrderCase) async {
        // Arrange
        let sources = TimelineSources()
        let journal = TimeRecorder([String]())
        for (name, sourceName, count) in [("s", "s", 1), ("a-first", "a", 1), ("b", "b", 1), ("a-second", "a", 2)] {
            let source = sources.named(sourceName)
            Self.startSleeper(name, seconds: 10, on: source.continuous, in: source, journal: journal) { "" }
            await source.continuous.sleepers(atLeast: count)
        }
        await sources.settle()

        // Act
        await ManualTimeline.advance(
            [TimelineMove(sources.a, .awake), TimelineMove(sources.b, .awake), TimelineMove(sources.s, .awake)], by: .seconds(10),
            order: scenario.order
        ) { () async in
            await sources.settle()
        }

        // Assert
        #expect(journal.value.map { $0.replacing(" at ", with: "") } == scenario.journal)
        #expect(sources.all.map(\.sleeperCount) == [0, 0, 0])
    }

    /// A woken sleeper's work that reaches another source (it starts a task there that sleeps five seconds more) is
    /// settled by the caller before the next wake, so that later sleeper wakes in the same advance, in its turn,
    /// before a sleeper due after it.
    @Test func workAWakeHandsToAnotherSourceSleepsThereAndWakesInTheSameAdvanceInItsTurn() async {
        // Arrange
        let sources = TimelineSources()
        let journal = TimeRecorder([String]())
        sources.a.activity.root("a10") {
            try? await sources.a.continuous.sleep(until: ManualClock.Instant(offset: .seconds(10)), tolerance: nil)
            journal.update { $0.append("a10") }
            sources.b.activity.root("b15") {
                try? await sources.b.continuous.sleep(until: ManualClock.Instant(offset: .seconds(15)), tolerance: nil)
                journal.update { $0.append("b15 at s=\(sources.s.continuous.now.offset.components.seconds)s") }
            }
        }
        Self.startSleeper("s20", seconds: 20, on: sources.s.continuous, in: sources.s, journal: journal) { "" }
        await sources.a.continuous.sleepers(atLeast: 1)
        await sources.s.continuous.sleepers(atLeast: 1)
        await sources.settle()

        // Act
        await ManualTimeline.advance(sources.moves(.awake), by: .seconds(30), order: .registration) { () async in
            await sources.settle()
        }

        // Assert
        #expect(journal.value == ["a10", "b15 at s=15s", "s20 at "])
        #expect(sources.all.map(\.sleeperCount) == [0, 0, 0])
        #expect(sources.b.activity.snapshot?.live == 0)
    }

    /// A source whose machine sleeps moves only its continuous clock, so its suspending sleeper stays parked, while an
    /// awake source beside it moves both; a negative advance moves nothing and still settles, before and after.
    @Test func anAsleepSourceMovesOnlyItsContinuousClockAndANegativeAdvanceMovesNothing() async {
        // Arrange
        let sources = TimelineSources()
        let journal = TimeRecorder([String]())
        Self.startSleeper("a-suspending", seconds: 10, on: sources.a.suspending, in: sources.a, journal: journal) { "" }
        Self.startSleeper("a-continuous", seconds: 10, on: sources.a.continuous, in: sources.a, journal: journal) { "" }
        Self.startSleeper("s-suspending", seconds: 10, on: sources.s.suspending, in: sources.s, journal: journal) { "" }
        await sources.a.suspending.sleepers(atLeast: 1)
        await sources.a.continuous.sleepers(atLeast: 1)
        await sources.s.suspending.sleepers(atLeast: 1)
        let moves = [TimelineMove(sources.s, .awake), TimelineMove(sources.a, .asleep)]
        let settles = TimeRecorder(0)

        // Act
        await ManualTimeline.advance(moves, by: .seconds(-5), order: .registration) { () async in
            settles.update { $0 += 1 }
        }
        await ManualTimeline.advance(moves, by: .seconds(60), order: .registration) { () async in
            await sources.settle()
        }

        // Assert
        #expect(settles.value == 2)
        #expect(journal.value.map { $0.replacing(" at ", with: "") } == ["s-suspending", "a-continuous"])
        #expect(sources.a.continuous.now.offset == .seconds(60))
        #expect(sources.a.suspending.now.offset == .zero)
        #expect(sources.s.suspending.now.offset == .seconds(60))
        #expect(sources.a.sleepers.map(\.label) == ["a-suspending"])
    }

    /// A settle that fails ends the advance at the wake it followed: the clocks stay at that deadline, the later sleeper
    /// stays parked, and the failure is the caller's own. The settle before the first step passes here; the one after
    /// the first wake fails.
    @Test func aFailingSettleEndsTheAdvanceAtTheWakeItFollowed() async {
        // Arrange
        let sources = TimelineSources()
        let journal = TimeRecorder([String]())
        Self.startSleeper("a5", seconds: 5, on: sources.a.continuous, in: sources.a, journal: journal) { "" }
        Self.startSleeper("b9", seconds: 9, on: sources.b.continuous, in: sources.b, journal: journal) { "" }
        await sources.a.continuous.sleepers(atLeast: 1)
        await sources.b.continuous.sleepers(atLeast: 1)

        // Act
        var failure: TimelineProbeFailure?
        do throws(TimelineProbeFailure) {
            let settles = TimeRecorder(0)
            try await ManualTimeline.advance(sources.moves(.awake), by: .seconds(20), order: .registration) { () async throws(TimelineProbeFailure) in
                await sources.settle()
                settles.update { $0 += 1 }
                if settles.value > 1 {
                    throw .refused
                }
            }
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == .refused)
        #expect(journal.value == ["a5 at "])
        #expect(sources.readings == "a=5s b=5s s=5s")
        #expect(sources.b.sleepers.map(\.label) == ["b9"])
    }

    /// Work a source still has to run when the advance starts (here a task waiting for the main actor the test holds)
    /// reaches its wait before any clock moves: its 50 ms sleep wakes in that advance, every clock reading 50 ms. Moved
    /// at once, the clocks reached 7.8 s before the task ran, and its sleep parked 50 ms after that, past the advance.
    @MainActor
    @Test func workAtTheAdvancesStartReachesItsWaitBeforeAnyClockMoves() async {
        // Arrange
        let sources = TimelineSources()
        let journal = TimeRecorder([String]())
        let source = sources.a
        source.activity.root("still to run") { await Self.sleepFiftyMilliseconds(on: source, sources: sources, into: journal) }

        // Act
        await ManualTimeline.advance(sources.moves(.awake), by: .milliseconds(7_800), order: .registration) { () async in
            await sources.settle()
        }

        // Assert
        #expect(journal.value == ["woke at \(Duration.milliseconds(50)), \(Duration.milliseconds(50)), \(Duration.milliseconds(50))"])
        #expect(sources.all.map(\.continuous.now.offset) == [Duration](repeating: .milliseconds(7_800), count: 3))
        #expect(source.sleeperCount == 0)
    }

    /// Sleeps 50 ms on `source`'s continuous clock on the main actor and records every clock's reading when it wakes.
    @MainActor
    private static func sleepFiftyMilliseconds(on source: ManualTimeSource, sources: TimelineSources, into journal: TimeRecorder<[String]>) async {
        try? await source.continuous.sleep(for: .milliseconds(50))
        journal.update { $0.append("woke at " + sources.all.map { "\($0.continuous.now.offset)" }.joined(separator: ", ")) }
    }

    /// Starts a tracked task `name` on `source` that sleeps on `clock` until `seconds` and records its name and what
    /// `reading` says at that instant.
    private static func startSleeper(
        _ name: String, seconds: Int, on clock: ManualClock, in source: ManualTimeSource, journal: TimeRecorder<[String]>,
        reading: @escaping @Sendable () -> String
    ) {
        source.activity.root(name) {
            try? await clock.sleep(until: ManualClock.Instant(offset: .seconds(seconds)), tolerance: nil)
            journal.update { $0.append("\(name) at \(reading())") }
        }
    }
}

/// Three manual sources named `a`, `b` and `s`, listed in that order.
private struct TimelineSources {
    /// The first source.
    let a = ManualTimeSource()
    /// The second source.
    let b = ManualTimeSource()
    /// The third source.
    let s = ManualTimeSource()

    /// The three, in order.
    var all: [ManualTimeSource] {
        [a, b, s]
    }

    /// The source called `name`.
    func named(_ name: String) -> ManualTimeSource {
        switch name {
        case "a": a
        case "b": b
        default: s
        }
    }

    /// All three moving as `motion` says, in order.
    func moves(_ motion: ClockMotion) -> [TimelineMove] {
        all.map { TimelineMove($0, motion) }
    }

    /// Every source's continuous clock: `a=5s b=5s s=5s`.
    var readings: String {
        "a=\(a.continuous.now.offset.components.seconds)s b=\(b.continuous.now.offset.components.seconds)s s=\(s.continuous.now.offset.components.seconds)s"
    }

    /// Awaits each source's quiescence.
    func settle() async {
        for source in all {
            await source.settle()
        }
    }
}

/// One wake order and the journal it gives.
struct TimelineOrderCase: Sendable, CustomTestStringConvertible {
    /// The order of same-deadline sleepers.
    let order: WakeOrder
    /// The names in wake order.
    let journal: [String]

    /// The order, as the test list shows it.
    var testDescription: String {
        "\(order)"
    }
}

/// The failure a probe settle throws.
private enum TimelineProbeFailure: Error, Equatable {
    /// The settle refused to go on.
    case refused
}
