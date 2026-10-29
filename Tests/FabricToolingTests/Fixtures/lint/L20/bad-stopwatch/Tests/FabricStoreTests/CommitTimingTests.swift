import FabricCore
import Testing

/// Times a commit with the diagnostics stopwatch and a clock's measure, which L20 refuses in a gating test.
struct CommitTimingTests {
    @Test func commitIsQuick() throws {
        // Arrange
        let watch = Stopwatch.start()
        // Act
        let spent = ContinuousClock().measure { commit() }
        // Assert
        #expect(watch.elapsed().milliseconds < 10 && spent < .milliseconds(10))
    }
}
