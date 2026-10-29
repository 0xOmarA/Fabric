import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        work.run(deadline: DispatchTime.now() + .seconds(1))

        // Assert
        #expect(work.done)
    }
}
