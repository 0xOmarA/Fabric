import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A thread opened from the header's Threads tab, in the real window (DESIGN.md 3.7.3, 3.9, C54, C65): the Threads tab
/// hides the conversation's transcript, and the thread card beside the list still acts on its own rows. Each act of a
/// row's message menu is chosen through the menu `menu(for:)` builds (never popped) and the item's own action, and what
/// it does is read where it lands: the reaction picker, the pasteboard, Forward…'s chooser, the pins write, the View
/// Source window, the report form, the delete question. ⌘T with focus in the card asks for a reaction.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabActsTests {
    /// The room holding the thread.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The thread's root, Alice's.
    nonisolated static let root = ThreadCardCompositionTests.root
    /// Alice's reply in the thread.
    nonisolated static let reply = ThreadCardCompositionTests.reply
    /// The account's own reply in the thread.
    nonisolated static let own = try! EventId("$own:fabric.test")
    /// The account's own message in the conversation, before the thread.
    nonisolated static let mine = try! EventId("$mine:fabric.test")

    /// Launches over two rooms, the first holding an own message, then Alice's root, her reply and an own reply, placed in the thread's order
    /// as the sync engine places live thread replies; the account may pin there, and the pins path is scripted.
    static func launch(laterReplies: [EventId] = []) async throws -> OpenWindow {
        var ownReply = SceneMessage(room: room, id: own.rawValue, type: "m.room.message", content: threadReply("see you there"), timestamp: 1_700_000_300_000)
        ownReply.sender = AppScene.me
        let thread = [
            SceneMessage.ownText(mine.rawValue, in: room, body: "on my way", at: 1_700_000_050_000),
            SceneMessage.text(root.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000),
            SceneMessage(room: room, id: reply.rawValue, type: "m.room.message", content: threadReply("the cafe"), timestamp: 1_700_000_200_000),
            ownReply,
        ] + laterReplies.enumerated().map { index, id in
            SceneMessage(room: room, id: id.rawValue, type: "m.room.message", content: threadReply("at noon?"), timestamp: 1_700_000_301_000 + Int64(index))
        }
        return try await OpenWindow.launch(rooms: 2, extra: thread, state: [0: [PinsCompositionTests.moderator, PinsCompositionTests.pins("[]")]]) {
            scene, account in
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                let first = [ThreadLiveReply(event: reply, root: root), ThreadLiveReply(event: own, root: root)]
                try ThreadOrder.appendLive(first + laterReplies.map { ThreadLiveReply(event: $0, root: root) }, batch: batch, in: &txn)
            }
            PinsCompositionTests.script(scene.transport, before: "[]", after: #"["$reply:fabric.test"]"#)
        }
    }

    /// A text reply in the thread saying `body`.
    static func threadReply(_ body: String) -> String {
        #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#
    }

    /// Shows the first room and opens its Threads tab, choosing no thread; returns once the list shows the thread.
    static func showThreadsTab(_ open: OpenWindow) async throws -> ThreadListViewController {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { list.displayed.contains { $0.id == root } }
        return list
    }

    /// Shows the first room, opens its Threads tab and chooses the thread there, as a click on its row does; returns
    /// once the card shows the root and both replies beside the list.
    static func openFromThreadsTab(_ open: OpenWindow) async throws {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { list.displayed.contains { $0.id == root } }
        let index = try #require(list.displayed.firstIndex { $0.id == root })
        await open.scene.settled { list.openThread(list.displayed[index].id) }
        await open.scene.settle { window.threadCard.timeline.displayed.count >= 3 }
    }

    /// Whether the layout is the one under test: the Threads tab shows, the conversation's transcript is hidden, and the
    /// thread card is open beside it.
    static func threadsTabWithCard(_ open: OpenWindow) -> Bool {
        let window = open.window
        return window.pane.tabContent === window.threadsTab && window.timeline.view.isHiddenOrHasHiddenAncestor && ThreadCardCompositionTests.cardIsOpen(open)
            && !window.threadCard.timeline.view.isHiddenOrHasHiddenAncestor
    }

    /// The message menu of `event`'s row in the card, as a secondary click on the row builds it; never shown.
    static func menu(of event: EventId, in open: OpenWindow) throws -> NSMenu {
        let card = open.window.threadCard.timeline
        card.view.layoutSubtreeIfNeeded()
        let row = try ThreadCardCompositionTests.rowView(of: event.rawValue, in: card)
        let window = try #require(open.window.window)
        let point = row.convert(CGPoint(x: row.bounds.maxX - 4, y: row.bounds.midY), to: nil)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                clickCount: 1, pressure: 1))
        return try #require(row.contextMenu(for: click))
    }

    /// The item of `action` in `menu`, by the menu's own title for it.
    static func item(_ action: TimelineRowAction, in menu: NSMenu) -> NSMenuItem? {
        guard let title = MessageMenu.groups(of: [action]).first?.first?.title else {
            return nil
        }
        return menu.items.first { $0.title == title }
    }

    /// Chooses `action` from `event`'s menu as a click on the item does: the item's action sent to its target. False when
    /// the menu has no such item.
    @discardableResult
    static func choose(_ action: TimelineRowAction, on event: EventId, in open: OpenWindow) throws -> Bool {
        let menu = try Self.menu(of: event, in: open)
        guard let item = Self.item(action, in: menu), let selector = item.action else {
            return false
        }
        return NSApplication.shared.sendAction(selector, to: item.target, from: item)
    }

    /// A pasteboard of the test's own, empty.
    static func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("fabric.threads-tab-acts.\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    /// Each act of the message menu of a card row, chosen with the Threads tab showing, does what it does beside the
    /// conversation: Add Reaction asks for the reaction, Copy and Copy Link fill the pasteboard, Forward… offers the
    /// other conversation, Pin writes the room's pins, View Source opens its window, Report… its form, and Delete… on the
    /// own reply asks first. Before the fix each of these did nothing, the pane dropping every act while the
    /// conversation's transcript was hidden.
    @Test func everyMessageMenuActWorksInACardOpenedFromTheThreadsTab() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.waitUntilOwned()
        try await Self.openFromThreadsTab(open)
        let window = open.window
        let prompts = open.scene.prompts
        prompts.confirmation = .cancelled
        let board = Self.pasteboard()
        defer { board.releaseGlobally() }
        window.pane.pasteboard = board
        let layout = Self.threadsTabWithCard(open)
        let offered = try Self.menu(of: Self.reply, in: open).items.map(\.title)
        let ownOffered = try Self.menu(of: Self.own, in: open).items.map(\.title)
        print("card menu on Alice's reply: \(offered); on the own reply: \(ownOffered)")

        // Act
        let reacted = try Self.choose(.react, on: Self.reply, in: open)
        await open.scene.settle { prompts.reactionChoices.count == 1 }
        let reactionAsked = prompts.reactionChoices.count

        let copied = try Self.choose(.copy, on: Self.reply, in: open)
        let copiedText = board.string(forType: .string)

        board.clearContents()
        let linked = try Self.choose(.copyLink, on: Self.reply, in: open)
        await open.scene.settle { board.string(forType: .string) != nil }
        let link = board.string(forType: .string)

        let forwarded = try Self.choose(.forward, on: Self.reply, in: open)
        await open.scene.settle { prompts.conversationChoices.count == 1 }
        let forwardChoices = prompts.conversationChoices.first?.map(\.room)

        let pinned = try Self.choose(.pin, on: Self.reply, in: open)
        let pinWrite = pinned ? await open.scene.transport.firstWrite(under: PinsCompositionTests.pinsPath) : nil
        let pinList = try PinsCompositionTests.pinned(in: pinWrite)

        let sourced = try Self.choose(.viewSource, on: Self.reply, in: open)
        await open.scene.settle { window.statistics.sourcesShown == 1 }
        let sourcesShown = window.statistics.sourcesShown

        let deleted = try Self.choose(.delete, on: Self.own, in: open)
        await open.scene.settle { prompts.confirmations.count == 1 }
        let deleteAsked = prompts.confirmations.map(\.message)
        let stillLayout = Self.threadsTabWithCard(open)

        let reported = try Self.choose(.report, on: Self.reply, in: open)
        let reportForm: Bool
        if case .report? = window.form?.kind {
            reportForm = true
        } else {
            reportForm = false
        }
        await open.close()

        // Assert
        #expect(layout)
        #expect(stillLayout)
        #expect(reacted && reactionAsked == 1)
        #expect(copied && copiedText == "the cafe")
        #expect(linked && link?.hasPrefix("https://matrix.to/#/") == true && link?.contains("$reply:fabric.test") == true)
        #expect(forwarded && forwardChoices?.contains(open.rooms[1]) == true)
        #expect(pinned && pinList == ["$reply:fabric.test"])
        #expect(sourced && sourcesShown == 1)
        #expect(reported && reportForm)
        #expect(deleted && deleteAsked == [AppCopy.deleteQuestion])
    }

    /// ⌘T (Conversation › Add Reaction) with focus in the card's timeline asks for a reaction to the card's message, the
    /// Threads tab showing; before the fix the item was enabled and did nothing.
    @Test func addReactionKeyInTheCardAsksForAReactionBesideTheThreadsTab() async throws {
        // Arrange
        let open = try await Self.launch()
        try await Self.openFromThreadsTab(open)
        let window = open.window
        let prompts = open.scene.prompts
        let card = window.threadCard.timeline
        let index = try #require(card.displayed.firstIndex { $0.id == .item(.event(Self.reply)) })
        window.window?.makeFirstResponder(card.table)
        card.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let layout = Self.threadsTabWithCard(open)
        let focusInCard = window.window?.firstResponder === card.table
        let enabled = window.canPerform(.react)

        // Act
        window.perform(.react)
        await open.scene.settle { prompts.reactionChoices.count == 1 }
        let asked = prompts.reactionChoices.count
        await open.close()

        // Assert
        #expect(layout)
        #expect(focusInCard)
        #expect(enabled)
        #expect(asked == 1)
    }

    /// The Threads tab with no thread open, focus in its list: Reply, Reply in Thread, Add Reaction and Edit Last Message
    /// are disabled, since the conversation's transcript they would act on is hidden, and ⌘E opens no editor there.
    /// Before the fix the first three were enabled and did nothing, and ⌘E opened an editor in the hidden transcript.
    @Test func messageCommandsAreDisabledOverTheThreadsTabWithNoThreadOpen() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        try await open.showRoomWithRows(open.rooms[0])
        let enabledOnMessages = [MenuCommand.reply, .react, .editLastMessage].filter(window.canPerform)
        let list = try await Self.showThreadsTab(open)
        window.window?.makeFirstResponder(list.table)
        let hidden = window.timeline.view.isHiddenOrHasHiddenAncestor && !window.split.isRightCardShown

        // Act
        let enabled = [MenuCommand.reply, .replyInThread, .react, .editLastMessage].filter(window.canPerform)
        window.perform(.editLastMessage)
        let editor = window.pane.inlineEditor
        let focusInList = window.window?.firstResponder === list.table
        await open.close()

        // Assert
        #expect(enabledOnMessages == [.reply, .react, .editLastMessage])
        #expect(hidden)
        #expect(enabled == [])
        #expect(editor == nil)
        #expect(focusInList)
    }

    @Test(arguments: [false, true])
    func upInsideAnEmptyReplyBoxEditsThatThreadsOwnReply(collapsed: Bool) async throws {
        // Arrange
        let later = try [EventId("$later-1:fabric.test"), EventId("$later-2:fabric.test")]
        let open = try await Self.launch(laterReplies: collapsed ? later : [])
        let list = try await Self.showThreadsTab(open)
        #expect(list.rows.contains { $0.item?.shownEvent == Self.own } == !collapsed)
        list.reply(in: Self.root)
        _ = await open.scene.rest()
        let field = try #require(list.replyComposer?.textView)

        // Act
        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let card = open.window.threadCard
        await open.scene.settle { card.inlineEditor != nil }

        // Assert
        #expect(open.window.pane.inlineEditor == nil)
        #expect(card.inlineEditor?.message.event == Self.own)
        #expect(card.inlineEditor?.composer.textView.string == "see you there")
        #expect(open.window.window?.firstResponder === card.inlineEditor?.composer.textView)
        await open.close()
    }

    /// The Threads tab with the thread open beside it and focus in the list: the message commands act on the open
    /// thread, which is what shows. ⌘R starts a reply in the card's box, never the conversation's; ⌘T asks for a
    /// reaction; ⌘E edits the own reply in its row of the card, with focus in the editor. Before the fix they acted on
    /// the hidden transcript and did nothing, or opened an editor there.
    @Test func messageCommandsActOnTheOpenThreadOverTheThreadsTab() async throws {
        // Arrange
        let open = try await Self.launch()
        try await Self.openFromThreadsTab(open)
        let window = open.window
        let prompts = open.scene.prompts
        let list = try #require(window.threadsTab)
        window.window?.makeFirstResponder(list.table)
        let layout = Self.threadsTabWithCard(open)
        let composer = try #require(window.threadCard.composer)

        // Act
        let enabled = [MenuCommand.reply, .react, .editLastMessage].filter(window.canPerform)
        window.perform(.reply)
        let cardReply = composer.replyState
        let mainReply = window.pane.composer?.replyState
        window.perform(.react)
        await open.scene.settle { prompts.reactionChoices.count == 1 }
        let asked = prompts.reactionChoices.count
        window.perform(.editLastMessage)
        let cardEditor = window.threadCard.inlineEditor?.message.event
        let mainEditor = window.pane.inlineEditor
        let focusInCard = (window.window?.firstResponder as? NSView)?.isDescendant(of: window.threadCard.view) == true
        await open.close()

        // Assert
        #expect(layout)
        #expect(enabled == [.reply, .react, .editLastMessage])
        #expect(cardReply == .replyingOrEditing)
        #expect(mainReply == ReplyState.none)
        #expect(asked == 1)
        #expect(cardEditor == Self.own)
        #expect(mainEditor == nil)
        #expect(focusInCard)
    }
}
