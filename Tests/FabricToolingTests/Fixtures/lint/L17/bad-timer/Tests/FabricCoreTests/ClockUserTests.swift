import Testing

/// A test that waits for the work it started.
struct ClockUserTests {
    /// The work finishes.
    @Test func workFinishes() async throws {
        // Arrange
        let work = Work()

        // Act
        let timer = Timer(timeInterval: 0.1, repeats: false) { _ in work.run() }
        work.keep(timer)

        // Assert
        #expect(work.done)
    }
}
