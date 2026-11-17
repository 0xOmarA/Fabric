import FabricUI
import Testing

/// What Export Room Keys says once the file is written: how many keys it holds, and how many could not be read and were
/// left out, when any were.
struct ExportFinishedCopyTests {
    /// An export that left keys out says how many, so the person knows the file does not hold every key; one that left
    /// none out says only how many it wrote. Before, both said only how many were written.
    @Test func anExportThatLeftKeysOutSaysHowMany() {
        // Arrange
        let partial = SecurityResult.completed(.exported(sessions: 40, skipped: 2))
        let whole = SecurityResult.completed(.exported(sessions: 40))

        // Act
        let partialText = SecurityCopy.result(partial)
        let wholeText = SecurityCopy.result(whole)

        // Assert
        #expect(partialText == "Exported 40 room keys. 2 could not be read and are not in the file.")
        #expect(wholeText == "Exported 40 room keys.")
    }
}
