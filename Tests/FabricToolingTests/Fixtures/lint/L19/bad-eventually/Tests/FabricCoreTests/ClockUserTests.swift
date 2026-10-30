import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        try await eventually("the work is done", timeout: .seconds(5), interval: .milliseconds(50)) { work.done }

        // Assert
        #expect(work.done)
    }
}
