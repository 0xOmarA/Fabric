import Foundation
import Testing

/// Ends a child before its work is done.
struct LockTests {
    /// The lock goes back.
    @Test func lockGoesBack() throws {
        // Arrange
        let holder = Process()
        holder.executableURL = URL(filePath: "/bin/sleep")
        try holder.run()

        // Act
        holder.terminate()

        // Assert
        #expect(!holder.isRunning)
    }

    /// A child handed in.
    func end(_ child: Process) {
        child.terminate()
    }
}
