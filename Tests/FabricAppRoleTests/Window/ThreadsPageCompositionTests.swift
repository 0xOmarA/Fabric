import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Threads page (DESIGN.md 3.4.3, Slack's Threads view): the Home list's Threads link shows, in the conversation
/// card's place, every thread the account took part in across its rooms under a header titled Threads, and is the
/// current link while the page shows. Escape leaves the page where it is, as Slack's Threads view is a destination, and
/// Back leaves it; a click on a card's message opens its thread in the thread's own conversation, and the page gives way.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsPageCompositionTests {
    /// The account's own thread in Room 1, which Alice answered.
    nonisolated static let mine = try! EventId("$mine:fabric.test")
    /// Alice's thread in Room 0, which the account answered last.
    nonisolated static let theirs = try! EventId("$theirs:fabric.test")
    /// Alice's thread in Room 0, which only Alice answered.
    nonisolated static let others = try! EventId("$others:fabric.test")

    @Test(arguments: [0, 1])
    func openingAndTypingInOneBurstWritesOnlyInTheChosenThread(fromRoom: Int) async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[fromRoom])
        let host = try #require(open.window.window)
        open.window.searchField.onOpenPage(.threads, [], "")
        host.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", host, modifiers: .function, code: 125))
        host.sendEvent(try ComposerFocusRealWindowTests.key("\r", host, code: 36))
        host.sendEvent(try ComposerFocusRealWindowTests.key("a", host, code: 0))
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[1] && open.window.threadCard.content?.root == Self.mine)
        #expect(open.window.threadCard.composer?.textView.string == "a")
        #expect(open.window.pane.composer?.textView.string.isEmpty == true)
        await open.close()
    }

    @Test func aReplyAtTheTopKeepsItsDestinationAndShowsItsOwnSend() async throws {
        let open = try await Self.launch()
        open.scene.transport.answer(.put, pathPrefix: ThreadsTabReplyCompositionTests.sendPrefix,
                                    status: 200, body: #"{"event_id":"$confirmed:fabric.test"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        window.contentMinSize = NSSize(width: 640, height: 280)
        SearchWindowTests.resize(window, to: NSSize(width: 960, height: 392))
        try Self.pressThreadsLink(in: open)
        let page = try #require(open.window.threadsPage)
        let list = page.threads
        await open.scene.settle { list.displayed.count == 2 }
        window.layoutIfNeeded()
        list.reply(in: Self.theirs)
        _ = await open.scene.rest()
        let editor = try #require(list.replyComposer)
        let index = try #require(list.rows.firstIndex { $0.id.root == Self.theirs && $0.id.place == .reply })
        let scroll = try #require(list.table.enclosingScrollView)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: list.table.rect(ofRow: index).minY))
        scroll.reflectScrolledClipView(clip)
        window.layoutIfNeeded()
        #expect(page.header.title.stringValue.contains("Room 0"))
        #expect(page.header.title.stringValue.contains("lunch at noon?"))
        await ThreadCardCompositionTests.send("Noon works", in: editor, open: open)
        _ = await open.scene.rest()
        let sent = try #require(list.rows.firstIndex { $0.item.map(ThreadsTabReplyCompositionTests.says("Noon works")) == true })
        let frame = list.table.rect(ofRow: sent)
        #expect(clip.bounds.minY <= frame.minY && frame.maxY <= clip.bounds.maxY)
        #expect(window.firstResponder === editor.textView)
        await open.close()
    }

    /// Moving from the composer to the page and back must never open toolbar suggestions, even transiently.
    @Test func changingPagesSkipsSearch() async throws {
        let open = try await Self.launch()
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let editor = try #require(open.window.pane.composer?.textView)
        #expect(window.makeFirstResponder(editor))
        let suggestions = open.window.searchField.driver.panel
        var presentations = 0
        let changed = suggestions.selectionChanged
        suggestions.selectionChanged = { [weak suggestions] in
            if suggestions?.isHidden == false { presentations += 1 }
            changed()
        }

        try Self.pressThreadsLink(in: open)
        let page = try #require(open.window.threadsPage)
        await open.scene.settle { page.threads.displayed.count == 2 }
        let onPage = window.firstResponder === page.keyboardTarget
        let entering = presentations
        open.window.perform(.back)
        await open.scene.settle { open.window.threadsPage == nil }
        let leaving = presentations - entering
        suggestions.selectionChanged = changed
        await open.close()

        #expect(onPage)
        #expect(entering == 0)
        #expect(leaving == 0)
    }

    /// The link puts the page over the conversation card: its header says Threads, and its cards are the account's two
    /// threads, the unread reply before the newer reply we wrote, each headed by its room's name. Alice's thread the account took
    /// no part in has no card, and the link shows as the current one.
    @Test func theThreadsLinkShowsEveryThreadTheAccountTookPartIn() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[0])

        try Self.pressThreadsLink(in: open)
        let page = try #require(open.window.threadsPage)
        await open.scene.settle { page.threads.displayed.count == 2 }
        let roots = page.threads.displayed.map(\.id)
        let rooms = page.threads.displayed.map(\.room)
        let names = roots.map { page.threads.conversationTitle(of: $0) }
        let over = page.view.isDescendant(of: open.window.conversationCard.view)
        let title = page.header.title.stringValue
        let current = open.session.list.currentLink
        let expectedRooms = open.rooms
        await open.close()

        #expect(roots == [Self.mine, Self.theirs])
        #expect(rooms == [expectedRooms[1], expectedRooms[0]])
        #expect(names == ["Room 1", "Room 0"])
        #expect(over)
        #expect(title == L10n.threadsPageTitle())
        #expect(current == .threads)
    }

    /// Escape leaves the page showing; Back leaves it for the conversation shown before, and the link is no longer the
    /// current one.
    @Test func escapeKeepsThePageAndBackLeavesIt() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let window = try #require(open.window.window)

        Self.pressEscape(in: window)
        let keptByEscape = open.window.threadsPage != nil
        open.window.perform(.back)
        let leftByBack = open.window.threadsPage == nil
        let current = open.session.list.currentLink
        let shown = open.session.shownRoom
        let expected = open.rooms[0]
        await open.close()

        #expect(keptByEscape)
        #expect(leftByBack)
        #expect(current == nil)
        #expect(shown == expected)
    }

    /// A reaction belongs to the room on the card, even when a different room is selected under Threads.
    @Test func reactionUsesTheCardsOwnConversation() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let threads = try #require(open.window.threadsPage?.threads)
        await open.scene.settle { threads.rows.contains { $0.item?.shownEvent == Self.mine } }
        let item = try #require(threads.rows.first { $0.item?.shownEvent == Self.mine }?.item)
        var received: [RoomId] = []
        threads.react = { interaction, target, room, _ in
            if interaction == .toggleReaction("💙"), target.shownEvent == Self.mine { received.append(room) }
        }
        threads.interact(.toggleReaction("💙"), on: item, anchor: nil)
        let expected = open.rooms[1]
        await open.close()
        #expect(received == [expected])
    }

    /// A click on the root of the account's thread in Room 1, pressed while Room 0 shows under the page, opens that thread
    /// in Room 1's thread panel, and the page gives way to Room 1.
    @Test func aCardsMessageOpensItsThreadInItsConversation() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let page = try #require(open.window.threadsPage)
        await open.scene.settle { page.threads.displayed.count == 2 && page.threads.rows.contains { $0.item?.shownEvent == Self.mine } }
        let row = try #require(page.threads.rows.firstIndex { $0.item?.shownEvent == Self.mine })
        let room = open.rooms[1]

        let opened = page.threads.openThread(fromRow: row)
        let retained = open.window.threadsPage === page
        await open.scene.settle { open.window.threadsPage == nil }
        let together = open.window.timeline.jumpRow(of: Self.mine) != nil && open.window.inspector.content == .thread(room, root: Self.mine)
        await open.scene.settle {
            open.window.threadsPage == nil && open.session.shownRoom == room && open.window.inspector.content == .thread(room, root: Self.mine)
                && open.window.split.isRightCardShown
        }
        let pageGone = open.window.threadsPage == nil
        let shown = open.session.shownRoom
        let thread = open.window.inspector.content
        let panel = open.window.split.isRightCardShown
        await open.close()

        #expect(opened)
        #expect(retained)
        #expect(together)
        #expect(pageGone)
        #expect(shown == room)
        #expect(thread == .thread(room, root: Self.mine))
        #expect(panel)
    }

    @Test func editFromThreadsWaitsForTheRightTranscript() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let list = try #require(controller.threadsPage?.threads)
        await open.scene.settle { list.displayed.count == 2 }
        let root = try #require(list.rows.first { $0.item?.shownEvent == Self.mine }?.item)

        list.perform(.edit, on: root)
        await open.scene.settle { controller.pane.inlineEditor != nil }

        #expect(open.session.shownRoom == open.rooms[1])
        #expect(controller.pane.inlineEditor?.message.event == Self.mine)
        #expect(controller.pane.inlineEditor?.composer.textView.string == "who has the notes?")
        #expect(controller.threadCard.inlineEditor == nil)
        await open.close()
    }

    @Test func editAReplyFromAnotherRoomUsesThatThreadAndKeepsTheDraft() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[1])
        try Self.pressThreadsLink(in: open)
        let list = try #require(controller.threadsPage?.threads)
        let mine = try EventId("$theirs-1:fabric.test")
        await open.scene.settle { list.rows.contains { $0.item?.shownEvent == mine } }
        let reply = try #require(list.rows.first { $0.item?.shownEvent == mine }?.item)
        list.reply(in: Self.theirs)
        _ = await open.scene.rest()
        let box = try #require(list.replyComposer?.textView)
        box.insertText("Next reply", replacementRange: box.selectedRange())

        list.perform(.edit, on: reply)
        let card = controller.threadCard
        await open.scene.settle { card.inlineEditor != nil && card.composer?.textView.string == "Next reply" }

        #expect(open.session.shownRoom == open.rooms[0])
        #expect(controller.pane.inlineEditor == nil)
        #expect(card.inlineEditor?.message.event == mine)
        #expect(card.inlineEditor?.composer.textView.string == "on it")
        #expect(card.composer?.textView.string == "Next reply")
        #expect(controller.window?.firstResponder === card.inlineEditor?.composer.textView)
        await open.close()
    }

    @Test func backFromEditingInTheMountedRoomReturnsToTheReplyBox() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let list = try #require(controller.threadsPage?.threads)
        await open.scene.settle { list.displayed.count == 2 }
        list.reply(in: Self.theirs)
        _ = await open.scene.rest()
        let field = try #require(list.replyComposer?.textView)

        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        await open.scene.settle { controller.threadCard.inlineEditor != nil }
        let editor = try #require(controller.threadCard.inlineEditor)
        #expect(editor.composer.textView.string == "on it")
        editor.cancel()
        #expect(controller.history.current?.target == .conversation)
        controller.perform(.back)
        _ = await open.scene.rest()

        let restored = try #require(controller.threadsPage?.threads)
        await open.scene.settle { restored.replyingIn == Self.theirs }
        #expect(restored.replyingIn == Self.theirs)
        #expect(controller.window?.firstResponder === restored.replyComposer?.textView)
        await open.close()
    }

    @Test func aNewerNavigationCancelsAPendingEdit() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let list = try #require(controller.threadsPage?.threads)
        await open.scene.settle { list.displayed.count == 2 }
        let root = try #require(list.rows.first { $0.item?.shownEvent == Self.mine }?.item)

        list.perform(.edit, on: root)
        _ = controller.startNavigation()
        _ = await open.scene.rest()

        #expect(open.session.shownRoom == open.rooms[0])
        #expect(controller.pane.inlineEditor == nil)
        #expect(controller.threadCard.inlineEditor == nil)
        await open.close()
    }

    @Test func upNeverEditsTheParentOrAnUnrelatedReply() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        let list = try #require(controller.threadsPage?.threads)
        await open.scene.settle { list.displayed.count == 2 }
        list.reply(in: Self.mine)
        _ = await open.scene.rest()
        let field = try #require(list.replyComposer?.textView)

        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        _ = await open.scene.rest()

        #expect(controller.threadsPage?.threads === list)
        #expect(controller.window?.firstResponder === field)
        #expect(controller.pane.inlineEditor == nil)
        #expect(controller.threadCard.inlineEditor == nil)
        await open.close()
    }

    @Test func returningFromAnotherRoomResumesTheReplyInItsOwnThread() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        try Self.pressThreadsLink(in: open)
        await open.scene.settle { controller.threadsPage?.threads.displayed.count == 2 }
        let list = try #require(controller.threadsPage?.threads)
        list.reply(in: Self.theirs)
        _ = await open.scene.rest()
        let editor = try #require(list.replyComposer).textView
        editor.insertText("Inside the thread", replacementRange: NSRange(location: NSNotFound, length: 0))
        let words = NSRange(location: 7, length: 3)
        editor.setSelectedRange(words)

        try await open.showRoomWithRows(open.rooms[1])

        #expect(controller.threadsPage == nil)
        let recent = controller.history.recent
        controller.perform(.back)
        await open.scene.settle { controller.threadsPage?.threads.replyComposer?.textView.string == "Inside the thread" }
        let reply = controller.threadsPage?.threads.replyComposer
        #expect(reply?.textView.string == "Inside the thread")
        #expect(controller.threadsPage?.threads.replyingIn == Self.theirs)
        #expect(controller.window?.firstResponder === reply?.textView)
        #expect(reply?.textView.selectedRange() == words)
        #expect(controller.window?.title == L10n.threadsPageTitle())
        #expect(controller.history.recent == recent)
        controller.perform(.forward)
        await open.scene.settle { controller.threadsPage == nil && open.session.shownRoom == open.rooms[1] }
        #expect(controller.threadsPage == nil && open.session.shownRoom == open.rooms[1])
        await open.close()
    }

    @Test func typingThroughEscapeFromSearchContinuesTheVisibleThreadsReply() async throws {
        let open = try await Self.launch()
        let controller = open.window
        let window = try #require(controller.window)
        try await open.showRoomWithRows(open.rooms[1])
        try Self.pressThreadsLink(in: open)
        let list = try #require(controller.threadsPage?.threads)
        await open.scene.settle { list.displayed.count == 2 }
        list.reply(in: Self.theirs)
        await open.scene.settle { list.replyComposer?.draftRestored == true }
        let box = try #require(list.replyComposer?.textView)
        box.insertText("Next", replacementRange: box.selectedRange())
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "notes") }
        await open.scene.settle { search.page.cards.count == 1 }
        await open.scene.settled { search.page.choose(Self.mine) }
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "!", charactersIgnoringModifiers: "!", isARepeat: false, keyCode: 18))
        controller.searchField.onEscape()
        window.sendEvent(key)
        await open.commandsSettled()
        #expect(controller.threadsPage?.threads.replyingIn == Self.theirs)
        #expect(controller.threadsPage?.threads.replyComposer?.textView.string == "Next!")
        #expect(controller.pane.composer?.textView.string == "")
        await open.close()
    }

    @Test func choosingTheAlreadyMountedRoomKeepsThreadsInHistory() async throws {
        let open = try await Self.launch()
        let controller = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        try Self.pressThreadsLink(in: open)
        await open.scene.settle { controller.threadsPage?.threads.displayed.count == 2 }

        open.session.open(room, origin: .pointer)
        _ = await open.scene.rest()

        #expect(controller.threadsPage == nil && controller.history.current?.target == .conversation)
        #expect(controller.window?.firstResponder is NSView)
        controller.perform(.back)
        _ = await open.scene.rest()
        #expect(controller.threadsPage?.threads.displayed.count == 2)
        #expect(controller.history.canStep(.forward))
        await open.close()
    }

    /// Presses the Home list's Threads link as VoiceOver's press, or a click, does.
    static func pressThreadsLink(in open: OpenWindow) throws {
        let list = open.session.list
        let index = try #require(list.rows.firstIndex { $0.id == .link(.threads) })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? SidebarLinkRowView)
        #expect(row.pressTarget.accessibilityPerformPress())
    }

    /// Sends Escape to `window`, as the keyboard does.
    static func pressEscape(in window: NSWindow) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        if let event { window.sendEvent(event) }
    }

    /// Two rooms with three threads: Alice's in Room 0 the account answered last, Alice's in Room 0 only she answered,
    /// and the account's own in Room 1 Alice answered; each thread's order is stored, so opening one asks the server for
    /// nothing.
    static func launch() async throws -> OpenWindow {
        let room0 = try RoomId("!room0:fabric.test")
        let room1 = try RoomId("!room1:fabric.test")
        let messages = [
            SceneMessage.ownText("$mine:fabric.test", in: room1, body: "who has the notes?", at: 1_700_000_100_000),
            SceneMessage.text("$theirs:fabric.test", in: room0, body: "lunch at noon?", at: 1_700_000_110_000),
            SceneMessage.text("$others:fabric.test", in: room0, body: "anyone around?", at: 1_700_000_120_000),
            Self.reply("$mine-1:fabric.test", in: room1, to: mine, from: AppScene.alice, at: 1_700_000_200_000),
            Self.reply("$others-1:fabric.test", in: room0, to: others, from: AppScene.alice, at: 1_700_000_300_000),
            Self.reply("$theirs-1:fabric.test", in: room0, to: theirs, from: AppScene.me, at: 1_700_000_400_000),
        ]
        let open = try await OpenWindow.launch(rooms: 2, extra: messages) { scene, account in
            let orders: [(RoomId, [ThreadLiveReply])] = [
                (room0, [try ThreadLiveReply(event: EventId("$others-1:fabric.test"), root: others), try ThreadLiveReply(event: EventId("$theirs-1:fabric.test"), root: theirs)]),
                (room1, [try ThreadLiveReply(event: EventId("$mine-1:fabric.test"), root: mine)]),
            ]
            for (room, replies) in orders {
                let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
                try await scene.writeAsOwner(of: account.key, projections: false) { transaction throws(StoreFailure) in
                    try ThreadOrder.appendLive(replies, batch: batch, in: &transaction)
                }
            }
        }
        await open.waitUntilOwned()
        return open
    }

    /// The reply `id` of `sender` in the thread of `root` in `room`.
    static func reply(_ id: String, in room: RoomId, to root: EventId, from sender: UserId, at timestamp: Int64) -> SceneMessage {
        SceneMessage(
            room: room, id: id, type: "m.room.message", content: ThreadRootFetchCompositionTests.threadReply("on it", to: root), timestamp: timestamp,
            sender: sender)
    }
}
