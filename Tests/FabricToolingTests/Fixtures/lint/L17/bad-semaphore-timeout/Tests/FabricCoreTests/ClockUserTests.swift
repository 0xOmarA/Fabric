import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        _ = semaphore.wait(timeout: limit)

        // Assert
        #expect(work.done)
    }
}
