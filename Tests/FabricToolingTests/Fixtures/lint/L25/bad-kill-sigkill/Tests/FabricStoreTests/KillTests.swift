import Darwin
import Testing

/// Kills a child with SIGKILL.
struct KillTests {
    /// The child dies.
    @Test func childDies() throws {
        // Arrange
        let child = try Child.start()

        // Act
        kill(child.pid, SIGKILL)
        _ = Darwin.kill(child.pid, 9)

        // Assert
        #expect(child.wait() == .killed)
    }
}
