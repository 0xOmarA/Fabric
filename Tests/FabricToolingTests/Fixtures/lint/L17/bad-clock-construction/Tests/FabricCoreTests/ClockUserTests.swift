import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        let clock = ContinuousClock()
        try await clock.sleep(for: .milliseconds(1))

        // Assert
        #expect(work.done)
    }
}
