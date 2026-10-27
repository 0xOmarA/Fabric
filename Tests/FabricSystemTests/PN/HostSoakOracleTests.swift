import Testing

/// PN-S28c's ten-minute oracle `HostSoakFloorGrowth` over samples written here: a peak the allocator keeps for a minute
/// or two and then returns must pass, and time-driven growth of the leak class's tenth must fail, so the system test
/// that reads it neither fails on one kept peak nor passes a leak (CR-W13-12).
struct HostSoakOracleTests {
    /// Round 7's `system-hostile` run (job 1024-033449-efdb): its ten minute samples flat at about 10 MiB, then a
    /// 3.6 MiB step in the ninth minute that was already falling in the tenth. Each minute's reading stands for its
    /// six ticks. The median-of-three oracle read 2.4 MiB of growth; the floor moved by 0.08 MiB.
    @Test func peakKeptOverTheLastTwoMinutesIsNoGrowth() throws {
        // Arrange
        let minutes: [Int64] = [11_895_648, 10_552_160, 10_650_464, 10_404_704, 10_732_384, 10_437_472, 10_666_848, 10_486_624, 14_254_944, 13_189_984]
        let samples = minutes.flatMap { Array(repeating: $0, count: 6) }

        // Act
        let growth = try #require(HostSoakFloorGrowth(samples))

        // Assert
        #expect(growth.bytes <= 1_024 * 1_024)
    }

    /// A peak of 20 MiB in the middle of the run, released a minute later, moves neither window's floor.
    @Test func releasedPeakBetweenTheWindowsIsNoGrowth() throws {
        // Arrange
        var samples = Array(repeating: Int64(10 * 1_024 * 1_024), count: 60)
        samples.replaceSubrange(30..<36, with: Array(repeating: Int64(30 * 1_024 * 1_024), count: 6))

        // Act
        let growth = try #require(HostSoakFloorGrowth(samples))

        // Assert
        #expect(growth.bytes == 0)
    }

    /// Growth of 13 MiB an hour (about 1.1 KB per accelerated safety pass), at every tick with a peak of 2 MiB every
    /// other minute on top, raises the floor by more than 1 MiB over the five minutes between the windows.
    @Test func steadyGrowthUnderRecurringPeaksIsGrowth() throws {
        // Arrange
        let perTick = Int64(13 * 1_024 * 1_024 / 360)
        let samples = (0..<60).map { tick in
            Int64(10 * 1_024 * 1_024) + perTick * Int64(tick) + (tick.isMultiple(of: 12) ? 2 * 1_024 * 1_024 : 0)
        }

        // Act
        let growth = try #require(HostSoakFloorGrowth(samples))

        // Assert
        #expect(growth.bytes > 1_024 * 1_024)
    }

    /// A floor that fell is negative growth, not zero.
    @Test func fallingFloorIsNegativeGrowth() throws {
        // Arrange
        let samples = (0..<60).map { tick in Int64(12 * 1_024 * 1_024) - Int64(tick) * 4_096 }

        // Act
        let growth = try #require(HostSoakFloorGrowth(samples))

        // Assert
        #expect(growth.bytes == -30 * 4_096)
    }

    /// Fewer samples than a warm-up and two separate windows have no floor growth.
    @Test func tooFewSamplesForTwoWindowsHaveNoGrowth() {
        // Arrange
        let samples = Array(repeating: Int64(10 * 1_024 * 1_024), count: 47)

        // Act
        let growth = HostSoakFloorGrowth(samples)

        // Assert
        #expect(growth == nil)
    }
}
