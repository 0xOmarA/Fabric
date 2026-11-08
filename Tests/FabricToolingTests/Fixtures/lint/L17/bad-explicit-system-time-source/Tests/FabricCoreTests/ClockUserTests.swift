import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work(clock: TimeSource.system)

        // Act
        work.run(on: TimeSource . system)

        // Assert
        #expect(work.done)
    }
}
