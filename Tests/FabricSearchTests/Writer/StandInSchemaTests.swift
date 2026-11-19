import FabricStore
import Foundation
import Testing

/// The writer's tests write a plain search file whose schema is `StandInSearchFileModule`. It must stay the real
/// schema (`SearchFileModule`) but for the tokenizer, or the tests prove the writer against tables the app does not
/// have.
struct StandInSchemaTests {
    /// Every creation statement equals the real one with `tokenize='fabric'` replaced by `tokenize='unicode61'`. Fails
    /// when the real schema changes and the stand-in does not.
    @Test func standInIsTheRealSchemaButTheTokenizer() {
        // Arrange
        let real = SearchFileModule.creation.map { "\($0)".replacingOccurrences(of: "tokenize='fabric'", with: "tokenize='unicode61'") }

        // Act
        let standIn = StandInSearchFileModule.creation.map { "\($0)" }

        // Assert
        #expect(standIn == real)
        #expect(StandInSearchFileModule.currentVersion == SearchFileModule.currentVersion)
    }
}
