import AppKit
import FabricAppRole
import FabricTestScratchTesting
import FabricUI
import Testing

/// The thread card's reply box through the production composition (DESIGN.md C54, C55): the same message box as the
/// conversation's, with "Reply…", which follows the last reply as Slack's thread pane places it and rests at the card's
/// foot once the replies fill the card.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadReplyBoxCompositionTests {
    /// A thread of one reply: the box sits 10 pt under the replies, well above the card's foot, and says "Reply…". A
    /// thread of forty replies: the replies fill the card and the box rests at its foot.
    @Test func threadBoxFollowsTheRepliesThenRestsAtTheFoot() async throws {
        // Arrange
        let short = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(short)
        let shortCard = short.window.threadCard
        shortCard.view.layoutSubtreeIfNeeded()
        let shortFrames = (box: shortCard.composerSurface.frame, list: shortCard.timeline.view.frame, lead: shortCard.composerSurface.placeholder.lead)
        await short.close()
        let long = try await ThreadCardCompositionTests.launch(replies: 40)

        // Act
        try await ThreadCardCompositionTests.openFromRepliesBar(long, rows: 41)
        let longCard = long.window.threadCard
        longCard.view.layoutSubtreeIfNeeded()
        let longFrames = (box: longCard.composerSurface.frame, list: longCard.timeline.view.frame, bounds: longCard.view.bounds)
        await long.close()

        // Assert
        #expect(shortFrames.box.minY > 100)
        #expect(shortFrames.list.minY == shortFrames.box.maxY + ComposerLayout.listGap)
        #expect(shortFrames.lead == "Reply…")
        #expect(longFrames.box.minY == 0)
        #expect(longFrames.list.maxY == longFrames.bounds.maxY)
        #expect(longFrames.list.minY == longFrames.box.maxY + ComposerLayout.listGap)
    }
}
