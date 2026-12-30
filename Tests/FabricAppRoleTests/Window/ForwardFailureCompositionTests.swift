import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// Forward… that sends no copy, through the production composition (DESIGN.md 3.8.5, 3.0): the failure shows in the
/// notice row [C56] of the composer of the card the row is on, as the composer's own send failure does, never in a
/// sheet or a toast, and no copy reaches the destination. The oracle is the composers' notices, the prompts and toasts
/// the window showed, and the destination's outgoing items.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ForwardFailureCompositionTests {
    /// Alice's message in Room 0, the one forwarded.
    nonisolated static let message = try! EventId("$m0-0:fabric.test")

    @Test func onlyTheCurrentConfirmationCanOpenTheForwardDestination() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let editor = try #require(window.pane.composer?.textView)
        editor.insertText("Waiting for a reply", replacementRange: editor.selectedRange())
        let row = try #require(window.timeline.displayed.first { $0.id == .item(.event(Self.message)) })
        var prior: ContentLinkButton?
        for room in open.rooms.dropFirst() {
            open.scene.prompts.conversation = room
            let previous = window.toasts.showing
            window.timeline.perform(.forward, on: row)
            await open.scene.settle { window.toasts.showing != nil && window.toasts.showing !== previous }
            let confirmation = try #require(window.toasts.showing)
            let link = try #require(confirmation.subviews.compactMap { $0 as? ContentLinkButton }.first)
            if let prior {
                prior.performClick(nil)
                #expect(window.toasts.showing === confirmation)
            }
            #expect(open.session.shownRoom == open.rooms[0])
            #expect(editor.string == "Waiting for a reply")
            prior = link
        }
        let link = try #require(prior)
        let shell = try #require(window.window as? ShellWindow)
        shell.keyboardNavigation = { true }
        try #require(shell.makeFirstResponder(link))
        await open.scene.time.advance(by: ToastView.onScreen + .milliseconds(100))
        #expect(window.toasts.showing != nil)
        #expect(shell.firstResponder === link)
        link.performClick(nil)
        await open.scene.settle { open.session.shownRoom == open.rooms[2] }
        #expect(window.toasts.showing == nil)
        window.perform(.back)
        await open.scene.settle { window.pane.composer?.textView.string == "Waiting for a reply" }
        #expect(open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    /// With the account's disk full, Alice picks Room 1 in the chooser for Forward… on her message in Room 0's
    /// timeline. The composer reports a full disk, no sheet or toast appears, and Room 1 holds no copy.
    @Test func forwardTheDiskCannotRecordIsSaidInTheConversationsComposer() async throws {
        var world: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            world = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        }
        let full = try #require(world)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let row = try #require(window.timeline.displayed.first { $0.id == .item(.event(Self.message)) })
        let composer = try #require(window.pane.composer)
        open.scene.prompts.conversation = open.rooms[1]
        full.fillDisk()

        await open.scene.settled { window.timeline.perform(.forward, on: row) }
        await open.scene.settle { composer.notice != nil }
        let notice = composer.notice
        let toast = window.toasts.showing
        full.releaseFull()
        let copies = try await open.session.surface.echoes.echoes(in: open.rooms[1])
        await open.close()

        #expect(open.scene.prompts.conversationChoices.map { $0.map(\.room) } == [[open.rooms[0], open.rooms[1]]])
        #expect(open.scene.prompts.forwardedMessages.map { $0?.senderID } == [AppScene.alice.rawValue], "the chooser showed no message (B-80)")
        #expect(notice == .forwardFailed(.diskFull))
        #expect(notice?.text == "The message wasn't forwarded because the disk is full.")
        #expect(open.scene.prompts.informations.isEmpty)
        #expect(toast == nil)
        #expect(copies.isEmpty)
    }

    /// The account's store cannot be read (the test VFS refuses every read of its folder) when Alice presses Forward… on
    /// her message in Room 0's timeline, so the conversations to offer cannot be listed: no chooser opens, the
    /// conversation card's composer says a storage problem kept the message from being forwarded, no sheet or toast
    /// shows, and Room 1 holds no copy.
    @Test func forwardWhoseConversationsTheStoreCannotReadIsSaidInTheConversationsComposer() async throws {
        var world: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            world = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        }
        let store = try #require(world)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let row = try #require(window.timeline.displayed.first { $0.id == .item(.event(Self.message)) })
        let composer = try #require(window.pane.composer)
        open.scene.prompts.conversation = open.rooms[1]
        store.refuseReads()

        await open.scene.settled { window.timeline.perform(.forward, on: row) }
        await open.scene.settle { composer.notice != nil }
        let notice = composer.notice
        let toast = window.toasts.showing
        store.allowReads()
        let copies = try await open.session.surface.echoes.echoes(in: open.rooms[1])
        await open.close()

        let readFailed = if case .forwardFailed(.storage(.io))? = notice { true } else { false }
        #expect(open.scene.prompts.conversationChoices.isEmpty)
        #expect(readFailed, "\(String(describing: notice))")
        #expect(notice?.text == "The message wasn't forwarded because of a storage problem.")
        #expect(open.scene.prompts.informations.isEmpty)
        #expect(toast == nil)
        #expect(copies.isEmpty)
    }

    /// With the thread card open on Room 0's thread, Forward… from the card on a message the store no longer holds
    /// (removed between the row's frame and the copy): the thread card's composer says the message was removed or can't
    /// be read, the conversation card's composer says nothing, no sheet or toast shows, and Room 1 holds no copy.
    @Test func forwardOfAMessageNoLongerReadableIsSaidInTheThreadCardsComposer() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = open.window
        let card = try #require(window.threadCard.timeline.model?.key)
        let threadComposer = try #require(window.threadCard.composer)
        let conversationComposer = try #require(window.pane.composer)
        let gone = try EventId("$gone:fabric.test")
        open.scene.prompts.conversation = open.rooms[1]

        await open.scene.settled { window.pane.forward(gone, card) }
        await open.scene.settle { threadComposer.notice != nil }
        let copies = try await open.session.surface.echoes.echoes(in: open.rooms[1])
        await open.close()

        #expect(card.thread == .thread(root: ThreadCardCompositionTests.root))
        #expect(threadComposer.notice == .forwardUnreadable)
        #expect(threadComposer.notice?.text == "The message wasn't forwarded because it was removed or can't be read any more.")
        #expect(conversationComposer.notice == nil)
        #expect(open.scene.prompts.informations.isEmpty)
        #expect(window.toasts.showing == nil)
        #expect(copies.isEmpty)
    }

    /// A failure survives closure of its source card and stays in the originating account until dismissed.
    @Test func forwardOfAnUnreadableMessageRemainsInTheSidebarAfterItsThreadCloses() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = open.window
        let card = try #require(window.threadCard.timeline.model?.key)
        let conversationComposer = try #require(window.pane.composer)
        let gone = ThreadCardCompositionTests.reply
        let destination = open.rooms[1]
        var confirm: ((ConversationAnswer) -> Void)?
        open.scene.prompts.holdConversation = { confirm = $0 }

        await open.scene.settled { window.pane.forward(gone, card) }
        await open.scene.settle { confirm != nil }
        let choose = try #require(confirm)
        let redaction = EditLifetimeCompositionTests.redactionResponse(of: gone, in: open.rooms[0])
        open.scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: redaction)
        await open.scene.settle { window.threadCard.timeline.model?.hidesRemovedMessage(gone) == true }
        window.closeThread()
        await open.scene.settled { choose(.chosen(destination)) }
        let failureLines = {
            window.windowHealth.footer.lines.filter {
                if case .forwardFailure? = $0.dismissal { return true }
                return false
            }
        }
        await open.scene.settle { !failureLines().isEmpty }
        let lines = failureLines()
        let line = try #require(lines.first)
        let fact = try #require(line.dismissal)
        let choice = try #require(open.scene.prompts.conversationChoices.first?.first { $0.room == destination })
        let closed = ThreadCardCompositionTests.cardIsGone(open)
        open.session.health.dismiss(fact)
        await open.scene.settle { failureLines().isEmpty }
        let remaining = failureLines()
        let copies = try await open.session.surface.echoes.echoes(in: destination)
        await open.close()

        #expect(closed)
        #expect(lines.count == 1 && remaining.isEmpty)
        #expect(line.text.contains(ComposerNotice.forwardUnreadable.text) && line.text.contains(choice.name))
        #expect(line.wrapsFullText && line.button == nil)
        #expect(conversationComposer.notice == nil && open.scene.prompts.informations.isEmpty)
        #expect(window.toasts.showing == nil && copies.isEmpty)
    }

    /// A local revision can arrive between the click and the read for submission.
    /// Neither the unreviewed edit nor the accompanying comment may be sent.
    @Test func forwardRechecksTheReviewedRevisionBeforeSendingItsComment() async throws {
        let original = EditLifetimeCompositionTests.own
        let open = try await OpenWindow.launch(rooms: 2, extra: [TimelineActionsTests.own(original.rawValue, body: "Print Monday")]) { scene, _ in
            scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: #"{"next_batch":"s1"}"#)
            scene.transport.hold(.get, TimelineActionsTests.syncPath)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        var confirm: ((ConversationAnswer) -> Void)?
        open.scene.prompts.holdConversation = { confirm = $0 }
        await open.scene.settled { window.pane.forward(original, open.timelineKey) }
        await open.scene.settle { confirm != nil }
        let choose = try #require(confirm)
        let edit = EditLifetimeCompositionTests.editResponse(of: original, in: open.rooms[0], body: "Wait until Thursday")
        open.scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: edit)
        await open.scene.settle { window.timeline.messagePreview(of: original)?.text.contains("Thursday") == true }
        let comment = FirstMessage(content: ["msgtype": "m.text", "body": "Please confirm"])
        await open.scene.settled { choose(.chosenWithComment(open.rooms[1], comment: comment)) }
        await open.scene.settle { window.pane.composer?.notice != nil }
        let notice = window.pane.composer?.notice
        let copies = try await open.session.surface.echoes.echoes(in: open.rooms[1])
        await open.close()

        #expect(notice == .forwardChanged)
        #expect(copies.isEmpty)
    }
}
