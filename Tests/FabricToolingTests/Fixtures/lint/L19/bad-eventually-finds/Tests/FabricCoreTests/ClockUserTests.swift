import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        let row = try await eventuallyFinds("the row") { work.row }
        work.keep(row)

        // Assert
        #expect(work.done)
    }
}
