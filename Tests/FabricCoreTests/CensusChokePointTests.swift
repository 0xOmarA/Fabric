import FabricCore
import FabricTestTime
import Testing

/// The FabricCore choke points of the resource census (backbone 6.4, CR-W13-70): a counted clock's sleepers, a
/// table-sized counter and a value owner's held amount each return to their baseline once the object or the wait ends
/// (the system clock's counted timers are covered by `SystemSleepTests` in FabricNetTests, the file allowed to arm
/// real timers), and a counter's wait for its count to fall ends at the close that makes it. Every check reads counts
/// after `settle()` or after the work returned: no test waits on real time.
struct CensusChokePointTests {
    /// The name of the clock-sleeper counter.
    private static let sleepers = CensusMeasure.live(CensusName("timers.clockSleepers"))

    /// A task asleep on a counted manual clock is one clock sleeper until the advance that wakes it, and the census is
    /// back where it started once the task ended.
    @Test func aSleeperOnACountedClockCountsUntilItWakes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let clock = OpenedClock.continuous(of: time.timeSource).counted(in: census)
        let before = census.snapshot()
        let sleeper = time.activity.root("sleeper") { try? await clock.sleep(for: .seconds(30)) }
        await time.continuous.sleepers(atLeast: 1)
        await time.settle()
        let asleep = census.snapshot()[Self.sleepers]

        // Act
        await time.advance(by: .seconds(30))
        await sleeper.value

        // Assert
        #expect(asleep == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// A sleep cancelled before its deadline leaves no sleeper behind: the cancellation ends the count with the wait.
    @Test func aCancelledSleepOnACountedClockLeavesNoSleeper() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let clock = OpenedClock.continuous(of: time.timeSource).counted(in: census)
        let before = census.snapshot()
        let sleeper = time.activity.root("sleeper") { try? await clock.sleep(for: .seconds(900)) }
        await time.continuous.sleepers(atLeast: 1)
        await time.settle()
        let asleep = census.snapshot()[Self.sleepers]

        // Act
        sleeper.cancel()
        await sleeper.value

        // Assert
        #expect(asleep == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// A table that grows and shrinks moves its counter by exactly its size change, and an emptied table reads zero with
    /// no imbalance.
    @Test func aTableSizedCounterFollowsTheTableBackToZero() {
        // Arrange
        let census = ResourceCensus.standalone()
        let entries = census.counter(CensusName("cache.entries"))

        // Act
        entries.moved(from: 0, to: 5)
        let grown = entries.current
        entries.moved(from: 5, to: 2)
        let shrunk = entries.current
        entries.moved(from: 2, to: 0)

        // Assert
        #expect(grown == 5)
        #expect(shrunk == 2)
        #expect(entries.current == 0)
        #expect(entries.imbalances == 0)
    }

    /// A wait for a counter of two objects to fall to none stays parked after the first close, which leaves one live,
    /// and ends `reached` at the second; a wait whose limit already holds ends at once.
    @Test func aWaitForTheCountToFallEndsAtTheCloseThatMakesIt() async {
        // Arrange
        let time = ManualTimeSource()
        let counter = ResourceCensus(activity: time.activity).counter(CensusName("test.objects"))
        counter.opened()
        counter.opened()
        let waiter = time.activity.root("waiter") { await counter.untilLive(atMost: 0) }
        await time.settle()

        // Act
        counter.closed()
        await time.settle()
        let parkedAfterFirst = time.activity.snapshot?.parked ?? []
        counter.closed()
        let end = await waiter.value
        let atOnce = await counter.untilLive(atMost: 0)

        // Assert
        #expect(parkedAfterFirst == ["waiter"])
        #expect(end == .reached)
        #expect(atOnce == .reached)
        #expect(counter.imbalances == 0)
    }

    /// A parked wait whose task is cancelled ends `cancelled` without a close, and a later close finds no wait left.
    @Test func aCancelledWaitForTheCountEndsCancelled() async {
        // Arrange
        let time = ManualTimeSource()
        let counter = ResourceCensus(activity: time.activity).counter(CensusName("test.objects"))
        counter.opened()
        let waiter = time.activity.root("waiter") { await counter.untilLive(atMost: 0) }
        await time.settle()

        // Act
        waiter.cancel()
        let end = await waiter.value
        counter.closed()

        // Assert
        #expect(end == .cancelled)
        #expect(counter.current == 0)
        #expect(time.activity.snapshot?.parked == [])
    }

    /// A held amount replaces what it held before, keeps the meter's peak, and gives everything back when its owner
    /// goes, even when the owner never set it to zero.
    @Test func aHeldAmountIsReleasedWhenItsOwnerGoes() {
        // Arrange
        let census = ResourceCensus.standalone()
        let meter = census.heldBytes(CensusName("sync.portion"))
        var amount: HeldAmount? = HeldAmount(in: meter)

        // Act
        amount?.holds(100)
        amount?.holds(40)
        let held = meter.current
        amount = nil

        // Assert
        #expect(held == 40)
        #expect(meter.reading == HeldReading(current: 0, peak: 100, imbalances: 0))
    }
}
