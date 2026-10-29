import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        try await Task.sleep(for: .milliseconds(10))

        // Assert
        #expect(work.done)
    }
}
