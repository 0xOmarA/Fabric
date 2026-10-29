import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        work.run(at: mach_absolute_time())

        // Assert
        #expect(work.done)
    }
}
