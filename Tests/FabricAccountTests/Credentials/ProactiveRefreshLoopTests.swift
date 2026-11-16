import FabricAPI
import FabricAccount
import FabricCore
import FabricTestTime
import Testing

/// The proactive refresh timer's loop on a manual clock (EI 1.10; backbone 3.7): every moment is fed by the test, every
/// read of the refresh count follows `settle()` or an `advance`, which return once the timer has decided and parked
/// again, and the refreshes are counted by a target double, so "nothing was refreshed" is an exact zero.
struct ProactiveRefreshLoopTests {
    /// Past the due instant the timer waits for the lease's first sync segment, then until 5 s after a path change,
    /// and only then refreshes, once.
    @Test func aDueTokenIsRefreshedOnceTheFirstSegmentCommittedAndFiveSecondsPassedSinceAPathChange() async {
        // Arrange
        let time = ManualTimeSource()
        let target = CountingRefreshTarget(phase: .due)
        let timer = ProactiveRefreshTimer(refresher: target, time: time.timeSource)
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let run = time.activity.root("test.timer") { await timer.run(moments.stream) }
        await time.settle()

        // Act
        let beforeSegment = await target.refreshes
        moments.continuation.yield(.pathChanged)
        moments.continuation.yield(.firstSegmentCommitted)
        await time.settle()
        let withinQuietTime = await target.refreshes
        let quietWait = time.nextDeadline
        await time.advance(by: ProactiveRefreshTimer.pathQuietTime)
        let afterQuietTime = await target.refreshes
        moments.continuation.finish()
        await run.value

        // Assert
        #expect(beforeSegment == 0)
        #expect(withinQuietTime == 0)
        #expect(quietWait?.after == .seconds(5))
        #expect(afterQuietTime == 1)
    }

    /// A due token whose refresh answers that the session ended is asked for once: the timer then waits for the next
    /// moment instead of asking again at once, so an ended session never spins.
    @Test func aRefreshThatEndedTheSessionIsAskedForOnce() async {
        // Arrange
        let time = ManualTimeSource()
        let target = EndedRefreshTarget()
        let timer = ProactiveRefreshTimer(refresher: target, time: time.timeSource)
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let run = time.activity.root("test.timer") { await timer.run(moments.stream) }
        await time.settle()

        // Act
        moments.continuation.yield(.firstSegmentCommitted)
        await time.settle()
        await time.advance(by: .seconds(60))
        let asked = await target.refreshes
        moments.continuation.finish()
        await run.value

        // Assert
        #expect(asked == 1)
    }

    /// Between `willSleep` and the next wake a due token is never refreshed, even after its first segment and a long
    /// wait; after the wake the first segment must commit again before it is.
    @Test func aDueTokenIsNotRefreshedFromWillSleepUntilTheFirstSegmentAfterTheWake() async {
        // Arrange
        let time = ManualTimeSource()
        let target = CountingRefreshTarget(phase: .due)
        let timer = ProactiveRefreshTimer(refresher: target, time: time.timeSource)
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let run = time.activity.root("test.timer") { await timer.run(moments.stream) }
        await time.settle()

        // Act
        var counts: [Int] = []
        for moment in [RefreshMoment.willSleep, .firstSegmentCommitted, .didWake, .firstSegmentCommitted] {
            moments.continuation.yield(moment)
            await time.settle()
            await time.advance(by: .seconds(70))
            counts.append(await target.refreshes)
        }
        moments.continuation.finish()
        await run.value

        // Assert
        #expect(counts == [0, 0, 0, 1])
    }

    /// `waitUntilParked(_:)` returns only once the loop has made its decision and gone back to waiting: held while the
    /// loop still reads the token's phase, it returns right after the loop parks.
    @Test func waitUntilParkedReturnsOnlyAfterTheLoopDecidedAndWentBackToWaiting() async {
        // Arrange
        let time = ManualTimeSource()
        let phaseRead = ClockFreeLatch()
        let target = CountingRefreshTarget(phase: .unscheduled, phaseRead: phaseRead)
        let timer = ProactiveRefreshTimer(refresher: target, time: time.timeSource)
        let moments = TrackedStream<RefreshMoment>.makeStream()
        let returned = ReturnFlag()
        let run = time.activity.root("test.timer") { await timer.run(moments.stream) }
        let waiter = time.activity.root("test.waiter") {
            await timer.waitUntilParked(1)
            returned.mark()
        }
        _ = await phaseRead.untilHeld(atLeast: 1)
        await time.settle()

        // Act
        let parksWhileDeciding = await timer.parkCount
        let returnedWhileDeciding = returned.isMarked
        phaseRead.open()
        await time.settle()
        let parksAfterDeciding = await timer.parkCount
        let returnedAfterDeciding = returned.isMarked
        moments.continuation.finish()
        await run.value
        await waiter.value

        // Assert
        #expect(parksWhileDeciding == 0)
        #expect(returnedWhileDeciding == false)
        #expect(parksAfterDeciding == 1)
        #expect(returnedAfterDeciding)
    }
}

/// A refresh target whose token phase the test sets: it counts the refreshes the timer asks for, and a refresh leaves
/// the token an hour from due. When given a latch, every read of the phase passes it first.
/// A target whose session the server ended: its token stays due and every refresh answers the end. After five asks it
/// stops being due, so a timer that asks again at once ends its run with five asks counted instead of spinning.
private actor EndedRefreshTarget: RefreshTarget {
    /// The schedule changes, which never yield.
    private let schedules = TrackedStream<TokenSchedule>.makeStream()
    /// The refreshes the timer asked for.
    private(set) var refreshes = 0

    /// Due until the fifth ask.
    func phase() -> TokenPhase {
        refreshes < 5 ? .due : .unscheduled
    }

    /// Counts the ask and answers the session's end.
    func refreshIfDue() -> ProactiveAttempt {
        refreshes += 1
        return .attempted(.ended(.softLoggedOut(.serverRequested)))
    }

    /// The stream that never yields.
    nonisolated func scheduleChanges() -> TrackedStream<TokenSchedule> {
        schedules.stream
    }
}

private actor CountingRefreshTarget: RefreshTarget {
    /// The phase the next read answers.
    private var current: TokenPhase
    /// What every read of the phase passes first, if anything.
    private let phaseRead: ClockFreeLatch?
    /// The schedule changes, which never yield: the tests feed moments only.
    private let schedules = TrackedStream<TokenSchedule>.makeStream()
    /// The refreshes the timer asked for.
    private(set) var refreshes = 0

    /// A target in `phase` whose phase reads pass `phaseRead`.
    init(phase: TokenPhase, phaseRead: ClockFreeLatch? = nil) {
        current = phase
        self.phaseRead = phaseRead
    }

    /// The phase, once the latch lets the read through.
    func phase() async -> TokenPhase {
        if let phaseRead {
            _ = await phaseRead.pass()
        }
        return current
    }

    /// Counts the refresh; the new pair is an hour from due.
    func refreshIfDue() -> ProactiveAttempt {
        refreshes += 1
        current = .notYetDue(remaining: .seconds(3_600))
        return .attempted(.refreshed(.initial))
    }

    /// The stream that never yields.
    nonisolated func scheduleChanges() -> TrackedStream<TokenSchedule> {
        schedules.stream
    }
}
