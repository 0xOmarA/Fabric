import Testing

@testable import FabricUI

/// Settings' recovery key offers Save to File… with first run's result words (C-235).
@MainActor
struct RecoveryKeySaveWordsTests {
    /// A verified save and a failure each say so with the file's name; a cancelled panel or no save says nothing.
    @Test func theSaveSaysHowItEnded() {
        // Arrange
        let name = "Fabric Recovery Key.txt"

        // Act
        let saved = RecoveryKeySaveWords.line(after: .saved(name))
        let failed = RecoveryKeySaveWords.line(after: .failed(name))
        let cancelled = RecoveryKeySaveWords.line(after: .cancelled)
        let none = RecoveryKeySaveWords.line(after: nil)

        // Assert
        #expect(saved == SetupCopy.recoveryKeySaved(to: name))
        #expect(failed == SetupCopy.recoveryKeyNotSaved(to: name))
        #expect(cancelled == nil && none == nil)
        #expect(RecoveryKeySaveWords.failed(.failed(name)) && !RecoveryKeySaveWords.failed(.saved(name)))
    }
}
