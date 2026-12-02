import FabricComponents
import Testing
@testable import FabricUI

/// The coverage note's links come after its sentences. A look on develop 141d22f044 read "Searched back to November 29 in
/// 1 conversation. Older messages are still downloading. Show Conversations Still preparing search: 50% of messages are
/// searchable so far.": the link ran into the next sentence as if it began it.
@MainActor
struct SearchCoverageNoteOrderTests {
    /// Two sentences, the first with Show Conversations: both sentences, then the link, last.
    @Test func theLinkFollowsTheLastSentence() {
        // Arrange
        let sentences = [
            SearchCoverageSentence(text: "Older messages are still downloading.", link: .showConversations),
            SearchCoverageSentence(text: "Still preparing search: 50% of messages are searchable so far.", link: nil),
        ]

        // Act
        let segments = SearchResultsPageController.noteSegments(sentences)
        let words = segments.map(\.text).joined()

        // Assert
        #expect(words == "These results cover only part of the message history. See gaps in search coverage")
        #expect(segments.last?.link == "fabric-search:show-conversations")
    }

    /// Two links, one of them named twice: each once, after the sentences, set apart.
    @Test func eachLinkComesOnceAfterTheSentences() {
        // Arrange
        let sentences = [
            SearchCoverageSentence(text: "One.", link: .showConversations),
            SearchCoverageSentence(text: "Two.", link: .tryAgain),
            SearchCoverageSentence(text: "Three.", link: .showConversations),
        ]

        // Act
        let words = SearchResultsPageController.noteSegments(sentences).map(\.text).joined()

        // Assert
        #expect(words == "These results cover only part of the message history. See gaps in search coverage · Try Again")
    }
}
