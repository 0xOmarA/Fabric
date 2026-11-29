import FabricCore
import FabricPresentation
@testable import FabricSearch
import Testing

/// Descriptions and highlights shared by the search surfaces.
@MainActor
struct SearchDescriptionTests {
    /// The query's room.
    static let room = try! RoomId("!glass:example.org")

    /// A message hit of `event` saying `text`, emphasising `emphasis`.
    static func hit(_ event: String, _ text: String, kind: SearchHitKind = .message, emphasis: SearchEmphasis = .queryTerms) -> SearchHit {
        SearchHit(event: try! EventId(event), room: room, key: SearchDocKey(rawValue: 1 << 20), text: UserText(text), kind: kind, emphasis: emphasis)
    }

    /// A conversation the directory offered by its address shows the address that matched (DESIGN 3.6.2): "road" finds
    /// no word of "Q3 Planning" but the local part of `#roadmap:example.org`, so the row shows that address; "plan" finds
    /// the name, so no address shows; "example" begins only the server part, which never names a conversation, so none
    /// shows either. Mistakes caught: the address shown whatever the name shows, the server part taken as a match.
    @Test func aConversationOfferedByItsAddressShowsTheAddressThatMatched() throws {
        // Arrange
        let conversation = SearchConversation(
            room: try RoomId("!q3:example.org"), name: "Q3 Planning", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false,
            addresses: ["#roadmap:example.org", "#q3-plan:example.org"])

        // Act
        let byAddress = conversation.matchedAddress(for: "road")
        let byName = conversation.matchedAddress(for: "plan")
        let byServer = conversation.matchedAddress(for: "example")

        // Assert
        #expect(byAddress == "#roadmap:example.org")
        #expect(byName == nil)
        #expect(byServer == nil)
    }

    /// A server hit marks the words the server highlighted ("planning" for the query "plans"), a local hit the query's
    /// terms as typed (a phrase in its quotes, a repeated term once), which the marking parses as the search did, and
    /// marks only what matched: the whole word "plans" it begins and "Q3" for "plan q3", never the "plan" inside "explanation"
    /// (spec M9). Mistakes caught: the query split on spaces (a quoted phrase marked as two words with their quotes,
    /// so never), the old marking of every substring.
    @Test func serverHitBoldsItsHighlights() {
        // Arrange
        let server = Self.hit("$s", "Q3 planning starts", emphasis: .serverHighlights([UserText("planning")]))
        let local = Self.hit("$l", "plans for Q3")

        // Act
        let serverMarks = SearchMessagePreview.marks(of: server, query: "plans")
        let localMarks = SearchMessagePreview.marks(of: local, query: "plans q3")
        let text = "an explanation of plans for Q3"
        let marked = SearchSuggestionRules.matchedRanges(in: text, query: SearchMessagePreview.marks(of: local, query: "plan q3").joined(separator: " "))
            .map { String(text[$0]) }
        let phrase = SearchSuggestionRules.matchedRanges(in: "the plans for q3", query: SearchMessagePreview.marks(of: local, query: "\"plans for\"").joined(separator: " "))
            .count

        // Assert
        #expect(serverMarks == ["planning"])
        #expect(localMarks == ["plans", "q3"])
        #expect(SearchMessagePreview.marks(of: local, query: #"Plans "for Q3" plans"#) == ["Plans", #""for Q3""#])
        #expect(marked == ["plans", "Q3"])
        #expect(phrase == 1)
    }
}
