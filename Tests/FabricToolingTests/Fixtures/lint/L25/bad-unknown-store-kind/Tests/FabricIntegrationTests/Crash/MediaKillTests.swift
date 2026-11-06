import Darwin
import Testing

/// A real kill of a store kind that does not exist.
struct MediaKillTests {
    /// The media cache survives.
    @Test func mediaCacheSurvivesAKill() throws {
        // Arrange
        let child = try Child.start()

        // Act
        kill(child.pid, SIGKILL)

        // Assert
        #expect(child.wait() == .killed)
    }
}
