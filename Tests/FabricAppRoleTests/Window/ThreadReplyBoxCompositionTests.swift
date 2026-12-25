import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// A thread keeps its own reply box at the foot of the card, with the root inset inside the scrolling list.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadReplyBoxCompositionTests {
    /// No amount of arriving content should move the person's active writing surface.
    @Test func shortAndLongThreadsKeepTheSameReplyTarget() async throws {
        let short = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(short)
        let shortCard = short.window.threadCard
        shortCard.view.layoutSubtreeIfNeeded()
        let shortFrames = (box: shortCard.composerSurface.frame, list: shortCard.timeline.view.frame, lead: shortCard.composerSurface.placeholder.lead)
        await short.close()
        let long = try await ThreadCardCompositionTests.launch(replies: 40)

        try await ThreadCardCompositionTests.openFromRepliesBar(long, rows: 41)
        let longCard = long.window.threadCard
        longCard.view.layoutSubtreeIfNeeded()
        let longFrames = (box: longCard.composerSurface.frame, list: longCard.timeline.view.frame, bounds: longCard.view.bounds)
        let rootInset = longCard.timeline.topInset
        await long.close()

        #expect(shortFrames.box.minY == longFrames.box.minY)
        #expect(shortFrames.list.minY == shortFrames.box.maxY + 12)
        #expect(shortFrames.lead == "Reply to thread…")
        #expect(longFrames.box.minY == 0)
        #expect(longFrames.list.maxY == longFrames.bounds.maxY)
        #expect(rootInset == 12)
        #expect(longFrames.list.minY == longFrames.box.maxY + 12)
    }

    /// A thread whose replies the store holds opens whole (the owner's report of 2026-11-24: the replies arrived after
    /// the card): the card's first shown state holds the root and every reply, its reply box visible where it rests,
    /// with no placeholder; nothing moves afterwards, and the box takes the keyboard.
    @Test(arguments: [1, 3])
    func aKnownThreadOpensWholeWithItsEditorInPlace(replies: Int) async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: replies)
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let window = open.window
        let card = window.threadCard
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        let placeholder = { card.view.subviews.compactMap { $0 as? ThreadPanelState }.first { !$0.isHidden } != nil }

        window.openThread(ThreadCardCompositionTests.root, in: key)
        var first: (rows: Int, editor: CGRect, hidden: Bool, placeholder: Bool)?
        await open.scene.settle {
            if first == nil, window.split.isRightCardShown {
                card.view.layoutSubtreeIfNeeded()
                first = (card.timeline.displayed.count, card.composerSurface.frame, card.composerSurface.isHidden, placeholder())
            }
            return first != nil
        }
        _ = await open.scene.rest()
        card.view.layoutSubtreeIfNeeded()
        let finalEditor = card.composerSurface.frame
        let finalRows = card.timeline.displayed.count
        let replyGap = card.timeline.view.frame.minY - finalEditor.maxY
        let tookFocus = window.window?.firstResponder === card.composer?.textView
        await open.close()

        let shown = try #require(first)
        #expect(shown.rows == replies + 1 && finalRows == replies + 1, "first \(shown.rows) rows, at rest \(finalRows)")
        #expect(!shown.hidden && !shown.placeholder)
        #expect(abs(shown.editor.minY - finalEditor.minY) <= 1, "first \(shown.editor), at rest \(finalEditor)")
        #expect(replyGap == 12)
        #expect(tookFocus)
    }

    /// A short thread whose root wraps onto more lines once the card narrows: the timeline measures its rows again at the
    /// new width and the root still shows whole
    /// under the header (none of it scrolled away).
    @Test func shortThreadKeepsEveryRowInViewWhenItsRowsGrow() async throws {
        let body = "Sharing a few field notes from our launch research, the strongest signal is keeping the first week simple, visible and fun."
        let open = try await ThreadCardCompositionTests.launch(rootBody: body)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let card = open.window.threadCard
        card.view.layoutSubtreeIfNeeded()
        let table = card.timeline.table
        let rootBefore = table.rect(ofRow: 0).height

        card.view.setFrameSize(CGSize(width: card.view.frame.width - 140, height: card.view.frame.height))
        card.view.layoutSubtreeIfNeeded()
        await open.scene.settle { table.rect(ofRow: 0).height > rootBefore }
        card.view.layoutSubtreeIfNeeded()
        let rows = table.rect(ofRow: table.numberOfRows - 1).maxY
        let list = card.timeline.view.frame.height
        let root = table.rect(ofRow: 0)
        let visible = table.visibleRect
        await open.close()

        #expect(root.height > rootBefore)
        #expect(rows <= list)
        #expect(visible.minY <= root.minY && visible.maxY >= root.maxY)
    }

    /// The status travels with a thread that takes over the window. Both writing
    /// fields still announce it without repeating it in the visible placeholder.
    @Test func threadKeepsProtectionVisibleWhileTyping() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        let window = open.window

        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.pane.composerSurface.layoutSubtreeIfNeeded()
        window.threadCard.composerSurface.layoutSubtreeIfNeeded()
        let conversation = window.pane.composerSurface.placeholder
        let card = window.threadCard
        let thread = card.composerSurface.placeholder
        let badge = try #require(card.header.subviews.compactMap { $0 as? HeaderPrivacyBadge }.first)
        let field = try #require(card.composer?.textView)
        let room = try #require(window.pane.composer?.textView)
        let spoken = [room, field].map { $0.accessibilityLabel() ?? "" }
        card.header.stacked = false
        card.header.layoutSubtreeIfNeeded()
        let shared = badge.isHidden && window.header.notEncryptedBadgeFrame != nil
        card.header.stacked = true
        field.insertText("A reply", replacementRange: NSRange(location: 0, length: 0))
        card.header.layoutSubtreeIfNeeded()
        let separate = !badge.isHidden && badge.frame.minX >= card.header.room.frame.maxX && badge.frame.maxX < card.header.more.frame.minX
        card.roomEncryptionChanged(notEncrypted: false, in: open.rooms[0])
        card.header.layoutSubtreeIfNeeded()
        let cleared = badge.isHidden
        await open.close()

        #expect(shared && separate && cleared)
        #expect(conversation.suffix == nil && thread.suffix == nil)
        #expect(thread.lead == "Reply to thread…")
        #expect(spoken.allSatisfy { $0.contains("not encrypted") })
    }

    /// In a one-to-one conversation neither box carries a room glyph, as Slack's "Message The colleague" has no padlock
    /// (owner/02): the conversation's box says "Message" and the person's name with no glyph, the thread card's header
    /// kind is a direct message, and its reply box's subject is the conversation box's, glyph left out too.
    @Test func directMessageBoxesCarryNoGlyph() async throws {
        let open = try await ThreadCardCompositionTests.launch(direct: true)
        let window = open.window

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

        #expect(conversation.subject.glyph == nil)
        #expect(!conversation.subject.name.isEmpty)
        #expect(conversation.placeholder.lead == "Message")
        #expect(conversation.placeholder.glyph == nil)
        #expect(conversation.placeholder.name == conversation.subject.name)
        #expect(thread.glyph == nil)
        #expect(thread == conversation.subject)
    }
}
