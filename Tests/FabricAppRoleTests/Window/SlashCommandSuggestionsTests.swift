import AppKit
import FabricAppRole
import FabricUI
import Foundation
import Testing

/// The composer's `/` list (ES 1.8.6, C-424).
struct SlashCommandSuggestionsTests {
    /// Every offered command says what it takes and what it does in the row's grey detail, `/invite` its person.
    @Test func everyCommandCarriesItsUsageAndDescription() async {
        // Arrange
        let source = SlashCommandSuggestions()
        let query = AutocompleteQuery(kind: .command, text: "", range: NSRange(location: 0, length: 1))

        // Act
        let offered = await source.suggestions(for: query, limit: 20)

        // Assert
        #expect(offered.map(\.title) == SlashCommandSuggestions.commands.map { "/" + $0 })
        #expect(offered.allSatisfy { ($0.detail?.count ?? 0) > 10 }, "\(offered.map(\.detail))")
        #expect(offered.first { $0.title == "/invite" }?.detail?.hasPrefix("@person") == true)
    }
}
