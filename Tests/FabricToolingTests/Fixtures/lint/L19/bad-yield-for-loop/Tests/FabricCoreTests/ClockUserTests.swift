import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        for _ in 0..<1_000 where !work.done { await Task.yield() }

        // Assert
        #expect(work.done)
    }
}
