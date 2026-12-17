import FabricComponents
import FabricCore
import FabricUI
import Testing

@testable import FabricPresentation
import FabricSync

/// The pills under a search result's text: Slack shows the replies, then one reaction, the account's own first.
@MainActor
@Suite
struct SearchResultPillsTests {
    /// Mistake: a reply pill for a message without replies, the replies after the reaction, or another person's
    /// reaction shown while the account reacted with another.
    @Test func repliesComeFirstThenTheAccountsOwnReaction() throws {
        let mine = ReactionItem(key: "🎉", count: 1, own: .confirmed(try EventId("$own:fabric.test")))
        let theirs = ReactionItem(key: "👍", count: 3, own: .none)

        let both = SearchPageCardView.pills(replies: 2, reactions: [theirs, mine])
        let none = SearchPageCardView.pills(replies: 0, reactions: [])
        let onlyTheirs = SearchPageCardView.pills(replies: 0, reactions: [theirs])

        #expect(both.map(\.words) == ["2", "🎉"])
        #expect(both.map(\.emoji) == [false, true])
        #expect(none.isEmpty)
        #expect(onlyTheirs.map(\.words) == ["👍"])
    }
}
