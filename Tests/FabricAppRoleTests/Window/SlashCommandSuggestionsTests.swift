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

    /// Ledger C-424: every command is listed under the label of its kind, each kind once and in one run, the message's
    /// commands first and the moderation commands last.
    @Test func everyCommandIsListedUnderItsKind() async {
        // Arrange
        let source = SlashCommandSuggestions()
        let query = AutocompleteQuery(kind: .command, text: "", range: NSRange(location: 0, length: 1))

        // Act
        let offered = await source.suggestions(for: query, limit: 20)
        let sections = offered.map(\.section)
        let runs = sections.enumerated().filter { $0.offset == 0 || sections[$0.offset - 1] != $0.element }.map(\.element)

        // Assert
        #expect(sections.allSatisfy { $0 != nil }, "\(zip(offered.map(\.title), sections).map { "\($0) \($1 ?? "none")" })")
        #expect(runs == ["Message", "Conversation", "Moderation"])
        #expect(offered.first { $0.title == "/ban" }?.section == "Moderation" && offered.first { $0.title == "/me" }?.section == "Message")
    }
}
