import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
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

    /// The root has a first frame, but the editor only first appears at the measured reply position.
    @Test(arguments: [1, 3])
    func knownRepliesNeverMoveAnAlreadyVisibleEditor(replies: Int) async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: replies)
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let window = open.window
        let card = window.threadCard
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)

        // Act
        window.openThread(ThreadCardCompositionTests.root, in: key)
        card.view.layoutSubtreeIfNeeded()
        let rootFirst = card.timeline.displayed.map(\.id) == [.item(.event(ThreadCardCompositionTests.root))]
        let hiddenWhileMeasuring = card.composerSurface.isHidden
        let noEarlyFocus = window.window?.firstResponder !== card.composer?.textView
        let visiblePlaceholder = {
            card.view.subviews.compactMap { $0 as? ThreadPanelState }.first { !$0.isHidden }
        }
        await open.scene.time.advance(by: .milliseconds(149))
        let showedEarly = visiblePlaceholder() != nil
        await open.scene.time.advance(by: .milliseconds(1))
        let heldRows = card.timeline.displayed.count == 1 && card.composerSurface.isHidden
        let waited = visiblePlaceholder() != nil
        var firstVisibleEditor: CGRect?
        await open.scene.settle {
            card.view.layoutSubtreeIfNeeded()
            if !card.composerSurface.isHidden, firstVisibleEditor == nil {
                firstVisibleEditor = card.composerSurface.frame
            }
            return card.timeline.displayed.count == replies + 1 && !card.composerSurface.isHidden
        }
        let finalEditor = card.composerSurface.frame
        let replyGap = card.timeline.view.frame.minY - finalEditor.maxY
        let tookFocus = window.window?.firstResponder === card.composer?.textView
        await open.close()

        // Assert
        #expect(rootFirst)
        #expect(hiddenWhileMeasuring && noEarlyFocus)
        #expect(!showedEarly && heldRows && waited)
        let first = try #require(firstVisibleEditor)
        #expect(abs(first.minY - finalEditor.minY) <= 1)
        #expect(replyGap == 10)
        #expect(tookFocus)
    }

    /// A short thread whose root wraps onto more lines once the card narrows: the timeline measures its rows again at the
    /// new width and the card sizes its list to the taller rows, so every row fits the list and the root shows whole
    /// under the header (none of it scrolled away).
    @Test func shortThreadKeepsEveryRowInViewWhenItsRowsGrow() async throws {
        // Arrange
        let body = "Sharing a few field notes from our launch research, the strongest signal is keeping the first week simple, visible and fun."
        let open = try await ThreadCardCompositionTests.launch(rootBody: body)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let card = open.window.threadCard
        card.view.layoutSubtreeIfNeeded()
        let table = card.timeline.table
        let rootBefore = table.rect(ofRow: 0).height

        // Act
        card.view.setFrameSize(CGSize(width: card.view.frame.width - 140, height: card.view.frame.height))
        card.view.layoutSubtreeIfNeeded()
        await open.scene.settle { table.rect(ofRow: 0).height > rootBefore }
        card.view.layoutSubtreeIfNeeded()
        let rows = table.rect(ofRow: table.numberOfRows - 1).maxY
        let list = card.timeline.view.frame.height
        let root = table.rect(ofRow: 0)
        let visible = table.visibleRect
        await open.close()

        // Assert
        #expect(root.height > rootBefore)
        #expect(rows <= list)
        #expect(visible.minY <= root.minY && visible.maxY >= root.maxY)
    }

    /// In a room without encryption the thread's box says "(not encrypted)" as the conversation's box does, from the room's
    /// facts as the header reads them.
    @Test func threadBoxSaysNotEncryptedAsTheConversationBoxDoes() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        let window = open.window

        // Act
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.pane.composerSurface.layoutSubtreeIfNeeded()
        window.threadCard.composerSurface.layoutSubtreeIfNeeded()
        let conversation = window.pane.composerSurface.placeholder
        let thread = window.threadCard.composerSurface.placeholder
        await open.close()

        // Assert
        #expect(conversation.suffix != nil)
        #expect(thread.lead == "Reply…")
        #expect(thread.suffix == conversation.suffix)
    }

    /// In a one-to-one conversation neither box carries a room glyph, as Slack's "Message The colleague" has no padlock
    /// (owner/02): the conversation's box says "Message" and the person's name with no glyph, the thread card's header
    /// kind is a direct message, and its reply box's subject is the conversation box's, glyph left out too.
    @Test func directMessageBoxesCarryNoGlyph() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(direct: true)
        let window = open.window

        // Act
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        await open.scene.settle {
            guard window.shownFacts?.room == open.rooms[0], case .person = window.header.content?.kind else {
                return false
            }
            return window.threadCard.content?.kind == .directMessage
        }
        window.pane.composerSurface.layoutSubtreeIfNeeded()
        window.threadCard.composerSurface.layoutSubtreeIfNeeded()
        let conversation = (subject: window.pane.composerSurface.subject, placeholder: window.pane.composerSurface.placeholder)
        let thread = window.threadCard.composerSurface.subject
        await open.close()

        // Assert
        #expect(conversation.subject.glyph == nil)
        #expect(!conversation.subject.name.isEmpty)
        #expect(conversation.placeholder.lead == "Message")
        #expect(conversation.placeholder.glyph == nil)
        #expect(conversation.placeholder.name == conversation.subject.name)
        #expect(thread.glyph == nil)
        #expect(thread == conversation.subject)
    }
}
