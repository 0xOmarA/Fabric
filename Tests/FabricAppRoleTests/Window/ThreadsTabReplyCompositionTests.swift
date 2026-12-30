import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// A Threads tab card's reply box (R8, DESIGN.md C54, Slack's `threads/028`): the thread's own composer with the thread's
/// one draft, live only in the card being typed in. Putting the box live sends nothing; Return sends one reply through
/// the composer's own path, which shows in the card, and then one threaded receipt reads the thread up to the newest reply
/// the card showed; what is typed stays while the cards move, and passes between the card and the thread panel both
/// ways.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabReplyCompositionTests {
    /// Where the room's messages are sent.
    static let sendPrefix = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.room.message/"
    /// Where the room's receipts are sent.
    static let receiptPrefix = "/_matrix/client/v3/rooms/!room0:fabric.test/receipt/"

    /// Sending from the card records one reply and reads the thread up to its newest shown message.
    @Test func aCardsReplyBoxSendsOnceAndThenReadsTheThread() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        open.scene.transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let newest = try #require(list.rows.last { row in
            if row.id.root == older, case .item(.event)? = row.item?.id { true } else { false }
        }?.item?.id)
        let before = ThreadsTabMenuCompositionTests.seenByOthers(in: open)

        list.reply(in: older)
        let composer = try #require(list.replyComposer)
        _ = await open.scene.rest()
        let afterGoingLive = ThreadsTabMenuCompositionTests.seenByOthers(in: open)
        let sendsBefore = open.scene.transport.requests(.put, under: Self.sendPrefix).count
        await ThreadCardCompositionTests.send("on my way", in: composer, open: open)
        await open.scene.settle { !open.scene.transport.requests(.post, under: Self.receiptPrefix).isEmpty }
        // Sync is still held back. Show the outgoing message and free the editor in the
        // same frame, before the homeserver sends the event back.
        _ = await open.scene.rest()
        let beforeSync = list.rows.filter { $0.id.root == older && $0.item.map(Self.says("on my way")) == true }
        #expect(beforeSync.count == 1)
        #expect(composer.textView.string.isEmpty)
        #expect(list.rows.first?.id.root == ThreadsTabCardsCompositionTests.newer)
        let row = try #require(beforeSync.first?.item?.id)
        var appearances: [Int] = []
        list.didApply = { [weak list] in
            guard let list else { return }
            let matches = list.rows.filter { $0.id.root == older && $0.item.map(Self.says("on my way")) == true }
            appearances.append(matches.count)
            #expect(list.rows.first?.id.root == ThreadsTabCardsCompositionTests.newer)
        }
        let sender = open.account.userId.rawValue
        let echo = #"{"next_batch":"s-sent","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$sent:fabric.test","type":"m.room.message","sender":"\#(sender)","origin_server_ts":1700000500000,"content":{"msgtype":"m.text","body":"on my way","m.relates_to":{"rel_type":"m.thread","event_id":"\#(older.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(older.rawValue)"}}}}],"limited":false}}}}}"#
        open.scene.transport.answer(.get, ThreadsTabCardsCompositionTests.syncPath, status: 200, body: echo)
        let sent = try EventId("$sent:fabric.test")
        await open.scene.settle { list.rows.contains { $0.id.root == older && $0.item?.shownEvent == sent } }
        _ = await open.scene.rest()
        list.didApply = {}
        #expect(!appearances.isEmpty && appearances.allSatisfy { $0 == 1 })
        #expect(list.rows.first { $0.item?.shownEvent == sent }?.item?.id == row)
        #expect(list.rows.count { $0.id.root == older && $0.item.map(Self.says("on my way")) == true } == 1)
        let sends = open.scene.transport.requests(.put, under: Self.sendPrefix).count - sendsBefore
        let receipts = open.scene.transport.requests(.post, under: Self.receiptPrefix)
        let receiptPaths = open.scene.transport.paths.filter { $0.hasPrefix(Self.receiptPrefix) }
        let shownInCard = list.rows.contains { $0.id.root == older && $0.item.map(Self.says("on my way")) == true }
        await open.close()

        #expect(list.replyingIn == older)
        #expect(afterGoingLive == before, "going live sent \(afterGoingLive.count - before.count) request(s)")
        #expect(sends == 1)
        #expect(shownInCard)
        #expect(receipts.count == 1)
        let receipt = try #require(receipts.first)
        var thread: String?
        if case .object(let object)? = receipt.json, case .string(let root)? = object["thread_id"] {
            thread = root
        }
        #expect(thread == older.rawValue, "\(String(describing: receipt.json))")
        if case .item(.event(let event)) = newest {
            #expect(receiptPaths.contains { $0.removingPercentEncoding?.hasSuffix(event.rawValue) == true }, "\(receiptPaths)")
        }
    }

    @Test func anExpandedCardKeepsItsOlderRepliesWhileSending() async throws {
        let open = try await ThreadsTabActsTests.launch(laterReplies: [EventId("$later:fabric.test")])
        open.scene.transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: #"{"event_id":"$sent:fabric.test"}"#)
        let list = try await ThreadsTabActsTests.showThreadsTab(open)
        let root = ThreadsTabActsTests.root
        let first = ThreadsTabActsTests.reply
        #expect(list.model?.showMoreReplies(of: root) == true)
        await open.scene.settle { list.rows.contains { $0.item?.shownEvent == first } }
        list.reply(in: root)
        _ = await open.scene.rest()
        let composer = try #require(list.replyComposer)
        var droppedReply = false
        list.didApply = { [weak list] in
            guard let list else { return }
            if !list.rows.contains(where: { $0.item?.shownEvent == first }) { droppedReply = true }
        }

        await ThreadCardCompositionTests.send("on my way", in: composer, open: open)
        _ = await open.scene.rest()

        #expect(list.rows.contains { $0.item.map(Self.says("on my way")) == true })
        #expect(!droppedReply)
        #expect(list.rows.contains { $0.item?.shownEvent == first })
        await open.close()
    }

    /// The next discussion should still be there after a new reply, even while composing in the first one.
    @Test func aNewReplyLeavesTheDraftAndItsNeighboursInPlace() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let newer = ThreadsTabCardsCompositionTests.newer
        list.reply(in: newer)
        let composer = try #require(list.replyComposer)
        composer.textView.insertText("keep me", replacementRange: NSRange(location: NSNotFound, length: 0))

        open.scene.transport.answer(.get, ThreadsTabCardsCompositionTests.syncPath, status: 200, body: ThreadsTabCardsCompositionTests.newReplySync)
        let latest = try EventId("$older-3:fabric.test")
        await open.scene.settle { list.rows.contains { $0.item?.shownEvent == latest } }
        #expect(list.rows.first?.id.root == newer)
        _ = await open.scene.rest()
        let stillLive = list.replyComposer === composer && list.replyingIn == newer
        let typed = composer.textView.string
        let hosted = composer.textView.isDescendant(of: list.table)
        await open.close()

        #expect(stillLive)
        #expect(typed == "keep me")
        #expect(hosted)
    }

    @Test(arguments: [false, true])
    func returningToAnUnfinishedReplyAfterAnotherThreadMoves(typeImmediately: Bool) async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        window.keyboardNavigation = { false }
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let root = ThreadsTabCardsCompositionTests.newer
        list.reply(in: root)
        let writer = try #require(list.replyComposer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("Meet at four.", replacementRange: writer.textView.selectedRange())
        writer.textView.setSelectedRange(NSRange(location: 8, length: 4))
        open.scene.transport.answer(.get, ThreadsTabCardsCompositionTests.syncPath, status: 200, body: ThreadsTabCardsCompositionTests.newReplySync)
        let latest = try EventId("$older-3:fabric.test")
        await open.scene.settle { list.rows.contains { $0.item?.shownEvent == latest } }
        let messages = try #require(HeaderTab.allCases.firstIndex(of: .messages))
        controller.header.tabs[messages].performClick(nil)
        let main = try #require(controller.pane.composer?.textView)
        main.insertText("Room note", replacementRange: main.selectedRange())
        let tab = try #require(HeaderTab.allCases.firstIndex(of: .threads))
        controller.header.tabs[tab].performClick(nil)
        if !typeImmediately { _ = await open.scene.rest() }
        window.sendEvent(try ComposerFocusRealWindowTests.key("5", window, code: 23))
        _ = await open.scene.rest()
        let returned = controller.threadsTab
        let text = returned?.replyComposer?.textView.string
        let focused = window.firstResponder === returned?.replyComposer?.textView
        let sameThread = returned?.replyingIn == root
        let untouched = main.string
        await open.close()
        #expect(sameThread && focused)
        #expect(text == "Meet at 5.")
        #expect(untouched == "Room note")
    }

    /// A draft typed in a card's box is in the thread panel's composer when the panel opens that thread; typed in the
    /// panel and the panel closed, it is in the card's box when the box goes live again.
    @Test func aDraftPassesBetweenTheCardAndThePanel() async throws {
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let window = open.window
        list.reply(in: older)
        let cardComposer = try #require(list.replyComposer)
        cardComposer.textView.insertText("from the card", replacementRange: NSRange(location: NSNotFound, length: 0))

        list.openThread(older)
        await open.scene.settle { window.threadCard.composer?.textView.string == "from the card" }
        let inPanel = window.threadCard.composer?.textView.string
        let cardLetGo = list.replyingIn == nil
        let panelComposer = try #require(window.threadCard.composer)
        let index = try #require(list.rows.firstIndex { $0.id.root == older && $0.id.place == .reply })
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true))
        let controls = TestViews.descendants(of: row).compactMap { $0 as? NSButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(!controls.contains { $0 is ThreadReplyRestButton })
        let link = try #require(controls.first { $0.accessibilityLabel() == "Reply in side panel" })
        window.window?.makeFirstResponder(list.table)
        link.performClick(nil)
        #expect(window.window?.firstResponder === panelComposer.textView)
        panelComposer.textView.insertText("from the panel", replacementRange: NSRange(location: 0, length: panelComposer.textView.string.utf16.count))
        window.closeThread()
        list.reply(in: older)
        let editor = try #require(list.replyComposer?.textView)
        let inCard = editor.string
        editor.insertText("!", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        _ = await open.scene.rest()
        let continued = editor.string
        await open.close()

        #expect(inPanel == "from the card")
        #expect(cardLetGo)
        #expect(inCard == "from the panel")
        #expect(continued == "from the panel!")
    }

    /// Whether a row's item is the sent reply: its echo saying `words`, or the message the send was answered with.
    static func says(_ words: String) -> (TimelineItem) -> Bool {
        { item in
            switch item.content {
            case .message(let message): message.header.event.rawValue == "$sent:fabric.test"
            case .outgoing(let echo): echo.body?.revealForDisplay().contains(words) == true
            default: false
            }
        }
    }
}
