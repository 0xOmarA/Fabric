import FabricComponents
import FabricCore
import FabricUI
import Testing

@testable import FabricPresentation
import FabricSync

/// The search card's reply action and reaction summaries.
@MainActor
@Suite
struct SearchResultPillsTests {
    /// Mistake: a reply pill for a message without replies, the replies after the reaction, or another person's
    /// reaction shown while the account reacted with another.
    @Test func repliesComeFirstThenTheAccountsOwnReaction() throws {
        let mine = ReactionItem(key: "🎉", count: 1, own: .confirmed(try EventId("$own:fabric.test")))
        let theirs = ReactionItem(key: "👍", count: 3, own: .none)

        let both = SearchPageCardView.pills(replies: .exact(2), reactions: [theirs, mine])
        let none = SearchPageCardView.pills(replies: .exact(0), reactions: [])
        let onlyTheirs = SearchPageCardView.pills(replies: nil, reactions: [theirs])

        #expect(both.map(\.words) == ["2", "🎉", "👍"])
        #expect(both.map(\.reactionCount) == [nil, 1, 3])
        #expect(both.compactMap(\.replyTitle) == ["View thread, 2 replies"])
        let partial = SearchPageCardView.pills(replies: .approximate(atLeast: 4), reactions: [])
        #expect(partial.first?.words == "4+" && partial.first?.replyTitle == "View thread, 4+ replies")
        #expect(none.isEmpty)
        #expect(onlyTheirs.map(\.words) == ["👍"])
    }
}
