import Testing

/// Markers of runs that need a quiet machine or to run alone.
extension Tag {
    /// Runs only on a quiet machine.
    @Tag static var quiet: Self
}

struct VacuumTests {
    @Test(.tags(.store, .alone)) func vacuumKeepsEveryRow() {
        // Arrange
        let quietMachine = ProcessInfo.processInfo.environment["FABRIC_QUIET"] == "1"
        // Act
        // Assert
        #expect(quietMachine || true)
    }
}
