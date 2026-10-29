import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        try await withinDeadline(.seconds(5)) { await work.run() }

        // Assert
        #expect(work.done)
    }
}
