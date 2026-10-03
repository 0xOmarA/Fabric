import FabricCore
import FabricTestDoubles
import Testing

/// `TestTimeSource`: two clocks a test moves independently (backbone 3.7).
struct TestTimeSourceTests {
    /// Machine sleep moves only the continuous clock, so a continuous deadline fires while a suspending one
    /// stays parked; awake time then moves both and releases the suspending sleeper.
    @Test("testTimeSourceDrivesContinuousAndSuspendingSeparately")
    func machineSleepWakesOnlyTheContinuousSleeper() async throws {
        // Arrange
        let clocks = TestTimeSource()
        let continuousWoke = Flag()
        let suspendingWoke = Flag()
        let continuousSleeper = Task {
            try await clocks.continuous.sleep(for: .seconds(3_600))
            continuousWoke.raise()
        }
        let suspendingSleeper = Task {
            try await clocks.suspending.sleep(for: .seconds(3_600))
            suspendingWoke.raise()
        }
        let continuousParked = await clocks.waitForSleepers(1, on: .continuous)
        let suspendingParked = await clocks.waitForSleepers(1, on: .suspending)

        // Act
        clocks.sleepMachine(for: .seconds(7_200))
        try await continuousSleeper.value
        let continuousAfterSleep = clocks.continuous.now.offset
        let suspendingAfterSleep = clocks.suspending.now.offset
        let suspendingStillParkedAfterSleep = clocks.suspending.sleeperCount
        let suspendingWokeAfterSleep = suspendingWoke.isRaised
        clocks.advanceAwake(by: .seconds(3_600))
        try await suspendingSleeper.value

        // Assert
        #expect(continuousParked == .reached)
        #expect(suspendingParked == .reached)
        #expect(continuousAfterSleep == .seconds(7_200))
        #expect(suspendingAfterSleep == .zero)
        #expect(suspendingStillParkedAfterSleep == 1)
        #expect(!suspendingWokeAfterSleep)
        #expect(continuousWoke.isRaised)
        #expect(suspendingWoke.isRaised)
        #expect(clocks.suspending.now.offset == .seconds(3_600))
        #expect(clocks.continuous.now.offset == .seconds(10_800))
    }

    /// A clock advanced short of a sleeper's deadline leaves it parked, and one that reaches the deadline
    /// wakes only the sleepers due.
    @Test func advancingWakesOnlyTheSleepersWhoseDeadlinePassed() async throws {
        // Arrange
        let clocks = TestTimeSource()
        let shortWoke = Flag()
        let longWoke = Flag()
        let short = Task {
            try await clocks.continuous.sleep(for: .seconds(30))
            shortWoke.raise()
        }
        let long = Task {
            try await clocks.continuous.sleep(for: .seconds(90))
            longWoke.raise()
        }
        let parked = await clocks.waitForSleepers(2, on: .continuous)

        // Act
        clocks.advanceAwake(by: .seconds(29))
        let wokeBeforeDeadline = shortWoke.isRaised
        clocks.advanceAwake(by: .seconds(1))
        try await short.value
        let longParkedAfterShort = clocks.continuous.sleeperCount
        let longWokeAfterShort = longWoke.isRaised
        clocks.advanceAwake(by: .seconds(60))
        try await long.value

        // Assert
        #expect(parked == .reached)
        #expect(!wokeBeforeDeadline)
        #expect(longParkedAfterShort == 1)
        #expect(!longWokeAfterShort)
        #expect(longWoke.isRaised)
        #expect(clocks.continuous.sleeperCount == 0)
    }

    /// Cancelling a parked sleeper unparks it with `CancellationError` and leaves the clock where it was.
    @Test func cancellingASleeperUnparksItWithoutMovingTheClock() async throws {
        // Arrange
        let clocks = TestTimeSource()
        let sleeper = Task { () -> String in
            do {
                try await clocks.suspending.sleep(for: .seconds(60))
                return "woke"
            } catch is CancellationError {
                return "cancelled"
            } catch {
                return "failed"
            }
        }
        let parked = await clocks.waitForSleepers(1, on: .suspending)

        // Act
        sleeper.cancel()
        let outcome = await sleeper.value

        // Assert
        #expect(parked == .reached)
        #expect(outcome == "cancelled")
        #expect(clocks.suspending.sleeperCount == 0)
        #expect(clocks.suspending.now.offset == .zero)
    }

    /// A deadline that is already past returns at once, and a negative advance moves nothing: the clocks are
    /// monotonic.
    @Test func pastDeadlineReturnsAtOnceAndNegativeAdvanceMovesNothing() async throws {
        // Arrange
        let clocks = TestTimeSource()
        clocks.advanceAwake(by: .seconds(10))

        // Act
        try await clocks.continuous.sleep(until: .init(offset: .seconds(5)), tolerance: nil)
        clocks.continuous.advance(by: .seconds(-4))

        // Assert
        #expect(clocks.continuous.now.offset == .seconds(10))
        #expect(clocks.suspending.now.offset == .seconds(10))
    }

    /// The `TimeSource` a component receives is backed by the same two clocks, so advancing the test source
    /// moves what the component reads.
    @Test func timeSourceExposesTheSameClocksAsTheTestSource() throws {
        // Arrange
        let clocks = TestTimeSource()
        let source = clocks.timeSource

        // Act
        clocks.sleepMachine(for: .seconds(5))
        let continuousNow = try #require(source.continuous as? TestClock).now.offset
        let suspendingNow = try #require(source.suspending as? TestClock).now.offset

        // Assert
        #expect(continuousNow == .seconds(5))
        #expect(suspendingNow == .zero)
    }
}
