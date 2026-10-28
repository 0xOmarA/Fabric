import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// A helper named like the C sleep is a declaration, never a sleep.
    func sleep(cycles: Int) async {}

    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        // Task.sleep, ContinuousClock.now and Date() in a comment never count.
        /* Thread.sleep(forTimeInterval: 1) in a block comment neither. */
        work.log("Task.sleep(for: .seconds(1)) and Date() in a string")
        let time = ManualTimeSource()
        try await time.continuous.sleep(for: .seconds(5))
        await time.advance(by: .seconds(5))
        try await clock.sleep(until: deadline)
        await sleep(cycles: 3)
        let parked = try await harness.run(until: intent, settles: .parked)
        work.run(at: Date(timeIntervalSince1970: 1_700_000_000), reading: time.continuousNow, parked: parked)
        work.store(DateComponents(), Timer.self, Duration.seconds(1))

        // Assert
        #expect(work.done)
    }
}
