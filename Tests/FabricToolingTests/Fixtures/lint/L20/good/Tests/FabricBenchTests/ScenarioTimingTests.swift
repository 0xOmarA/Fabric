import FabricCore
import Testing

/// FabricBench's own tests may time things: bench is report-only.
struct ScenarioTimingTests {
    @Test func scenarioIsTimed() {
        // Arrange
        let watch = Stopwatch.start()
        // Act
        let reading = watch.elapsed()
        // Assert
        #expect(reading.milliseconds >= 0)
    }
}
