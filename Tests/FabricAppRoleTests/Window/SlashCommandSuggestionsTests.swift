import AppKit
import FabricAppRole
import FabricUI
import Foundation
import Testing

/// The composer's `/` list (ES 1.8.6, C-424).
struct SlashCommandSuggestionsTests {
    /// Every offered command shows what it takes after its name and says what it does, `/invite` its person, and
    /// `/leave`, which takes nothing, shows its name alone.
    @Test func everyCommandCarriesItsUsageAndDescription() async {
        // Arrange
        let source = SlashCommandSuggestions()
        let query = AutocompleteQuery(kind: .command, text: "", range: NSRange(location: 0, length: 1))

        // Act
        let offered = await source.suggestions(for: query, limit: 20)

        // Assert
        #expect(offered.map { $0.title.split(separator: " ").first.map(String.init) } == SlashCommandSuggestions.commands.map { "/" + $0 })
        #expect(offered.allSatisfy { ($0.detail?.count ?? 0) > 10 }, "\(offered.map(\.detail))")
        #expect(offered.first { $0.title.hasPrefix("/invite") }?.title == "/invite [@person]")
        #expect(offered.contains { $0.title == "/leave" })
        #expect(offered.first { $0.title.hasPrefix("/me") }.map { $0.insertion == .text("/me ") } == true)
    }

    /// As in Slack's command menu, the commands are listed without headings, each with the app's picture.
    @Test func commandsAreListedWithoutHeadingsUnderTheAppsPicture() async {
        // Arrange
        let source = SlashCommandSuggestions()
        let query = AutocompleteQuery(kind: .command, text: "", range: NSRange(location: 0, length: 1))

        // Act
        let offered = await source.suggestions(for: query, limit: 20)

        // Assert
        #expect(offered.allSatisfy { $0.section == nil && $0.leading == .app })
    }
}
