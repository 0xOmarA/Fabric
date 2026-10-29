/// Wall-clock figures of a catch-up, reported and never gating.
struct CatchUpReportTests {
    /// Reports how long a catch-up takes.
    @Test func catchUpReportsItsDuration() async throws {
        // Arrange
        let started = ContinuousClock.now

        // Act
        try await Task.sleep(for: .milliseconds(1))

        // Assert
        report(started.duration(to: ContinuousClock.now))
    }
}
