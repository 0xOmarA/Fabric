import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Quit uses AppKit's actual termination path in an isolated application whose windows are offscreen.
@Suite(.scratchDirectory)
struct ShortcutQuitWindowGuiTests {
    /// A reassigned Quit key reaches the termination delegate exactly once.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "gui"))
    func assignedQuitKeyReachesTheTerminationDelegate() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "shortcut-quit")

        // Act
        let result = try await QuitChild.run(.assignedKey, folder: folder)

        // Assert
        #expect(result == QuitScenario.assignedKey.expected)
    }
}
