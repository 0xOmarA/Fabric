import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The thread card in the window (DESIGN.md 3.9, C54), through the production composition: the replies bar and Reply in
/// Thread open it beside the conversation with focus in its composer; its composer sends `m.thread` replies and Reply in
/// it answers within the thread, the card staying open; typing and the message commands follow the card with focus;
/// Escape, another conversation and a status close it with nothing of it left behind; ⋯ opens the root's menu with the
/// root scrolled away; a reply to someone the account blocked leads nowhere.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadCardCompositionTests {
    /// The thread's root, Alice's.
    nonisolated static let root = try! EventId("$root:fabric.test")
    /// Alice's reply in the thread.
    nonisolated static let reply = try! EventId("$reply:fabric.test")
    /// The selector Escape sends.
    static let cancel = #selector(NSResponder.cancelOperation(_:))

    /// Launches over two rooms, the first holding Alice's root (saying `rootBody`) and `replies` thread replies (the first
    /// `$reply`), placed in the thread's order as the sync engine places live thread replies. `inlineCode` gives each a chip.
    /// `streaming` records an earlier owner's sync position for threads that need to fetch their history on first open.
    /// A reported count above the locally placed replies forces a server fetch even when the room has no gaps.
    static func launch(
        replies: Int = 1, rootBody: String = "where should we meet?", direct: Bool = false, laterMessages: Int = 0, inlineCode: Bool = false,
        streaming: Bool = false, orderReplies: Bool = true, reportedReplies: Int? = nil, state: [Int: [SceneState]] = [:],
        messagesPerRoom: Int = 0, secondAccount: Bool = false
    ) async throws -> OpenWindow {
        let room = try RoomId("!room0:fabric.test")
        let ids = try (0..<replies).map { $0 == 0 ? reply : try EventId("$reply\($0):fabric.test") }
        /// The optional formatted body, common to the root and replies in the appearance test.
        let formatted = inlineCode ? #","format":"org.matrix.custom.html","formatted_body":"<code>code</code> after""# : ""
        var rootMessage = SceneMessage(
            room: room, id: root.rawValue, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(rootBody)"\#(formatted)}"#,
            timestamp: 1_700_000_100_000)
        if let reportedReplies {
            let latest = ThreadPanelOpensInOneFrameTests.serverReply
            rootMessage.unsigned = #"{"m.relations":{"m.thread":{"count":\#(reportedReplies),"current_user_participated":false,"latest_event":\#(latest)}}}"#
        }
        let thread = [rootMessage]
            + ids.enumerated().map { index, id in
                SceneMessage(
                    room: room, id: id.rawValue, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"reply \#(index)"\#(formatted),"m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#,
                    timestamp: 1_700_000_200_000 + Int64(index) * 1_000)
            }
            + (0..<laterMessages).map { index in
                SceneMessage.text("$later\(index):fabric.test", in: room, body: "later message \(index)", at: 1_700_000_300_000 + Int64(index) * 1_000)
            }
        return try await OpenWindow.launch(rooms: 2, messages: messagesPerRoom, extra: thread, state: state) { scene, account in
            if secondAccount {
                let other = try await scene.signInSecondAccount()
                try await scene.join([SceneRoom(room: room, name: "Same room")], in: other.key)
            }
            if streaming {
                try await scene.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{}}"#, in: account.key)
            }
            if direct {
                try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["\#(room.rawValue)"]}"#, in: account.key)
            }
            if orderReplies {
                let live = ids.map { ThreadLiveReply(event: $0, root: root) }
                let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
                try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                    try ThreadOrder.appendLive(live, batch: batch, in: &txn)
                }
            }
        }
    }

    /// Shows the first room and presses the root's replies bar, as a click does, inside a scene operation, so the card's
    /// composer's sends are tracked work of the scene; returns once the card shows its root and replies.
    static func openFromRepliesBar(_ open: OpenWindow, rows: Int = 2, fromTimeline: Bool = false) async throws {
        try await open.showRoomWithRows(open.rooms[0])
        let timeline = open.window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(root)) })
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        let bar = try #require(row.accessibilityChildren()?.compactMap { $0 as? RepliesBarView }.first)
        if fromTimeline { try #require(open.window.window?.makeFirstResponder(timeline.table) == true) }
        await open.scene.settled { _ = bar.accessibilityPerformPress() }
        await open.scene.settle { open.window.threadCard.timeline.displayed.count >= rows }
    }

    /// Whether the card shows the thread of the root, beside the conversation, its header in the right card's slot.
    static func cardIsOpen(_ open: OpenWindow) -> Bool {
        let window = open.window
        return window.inspector.content == .thread(open.rooms[0], root: root) && window.split.isRightCardShown
            && window.sideCard.slots.controller(in: .header) === window.threadCard.headerSlot && window.threadCard.composer != nil
    }

    /// Whether nothing of the card is left: not shown, no header in the slot, its timeline and composer let go of the
    /// thread.
    static func cardIsGone(_ open: OpenWindow) -> Bool {
        let window = open.window
        return window.inspector.content != .thread(open.rooms[0], root: root) && !window.split.isRightCardShown
            && window.sideCard.slots.controller(in: .header) == nil && window.threadCard.composer == nil && window.threadCard.timeline.model == nil
    }

    /// Enter through the text view so a second message typed while the first awaits its row is
    /// queued with its Return, as it is for the user.
    static func send(_ text: String, in composer: ComposerController, open: OpenWindow) async {
        composer.textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await open.scene.settled { await composer.sendsSettled() }
    }

    /// The local timeline read can outlast the first few keys of a reply. None of them may
    /// reach the conversation, including a Return typed before the panel appears.
    @Test func typingDuringThreadOpeningBelongsOnlyToTheReply() async throws {
        let open = try await Self.launch(replies: 3)
        let controller = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let shell = try #require(controller.window as? ShellWindow)
        let main = try #require(controller.pane.composer)
        try #require(shell.makeFirstResponder(main.textView))
        main.textView.insertText("keep", replacementRange: NSRange(location: NSNotFound, length: 0))
        let key = TimelineKey(account: open.session.surface.key, room: room, thread: .main)
        let keys = try [("h", UInt16(4)), ("i", 34), ("\r", 36)].map { try ComposerFocusRealWindowTests.key($0.0, shell, code: $0.1) }

        controller.openThread(Self.root, in: key)
        for event in keys { shell.sendEvent(event) }
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { _ in true }
        let kept = main.textView.string
        await open.close()

        #expect(kept == "keep")
        #expect(sent?.content["body"] == "hi")
        #expect(sent?.thread == .thread(root: Self.root))
        #expect(ThreadComposerCompositionTests.relation(of: sent)?["event_id"] == .string(Self.root.rawValue))
    }

    /// Cancel and immediate typing must not publish a fragment to the parent room.
    @Test(arguments: [false, true])
    func cancellingNewMessageResumesTheSelectedWordInTheReply(throughSearch: Bool) async throws {
        let open = try await Self.launch()
        try await Self.openFromRepliesBar(open)
        let window = open.window
        let shell = try #require(window.window as? ShellWindow)
        let reply = try #require(window.threadCard.composer)
        await open.scene.settle { reply.draftRestored }
        try #require(shell.makeFirstResponder(reply.textView))
        reply.textView.insertText("Print at 9?", replacementRange: reply.textView.selectedRange())
        reply.textView.setSelectedRange(NSRange(location: 9, length: 1))
        let keys = try [("1", UInt16(18)), ("0", 29), ("\r", 36)].map { try ComposerFocusRealWindowTests.key($0.0, shell, code: $0.1) }
        if throughSearch {
            window.perform(.search)
            let search = try #require(window.search)
            await open.scene.settled { search.search(for: "meet") }
            await open.scene.settle { search.isOpen }
        }
        window.perform(.newMessage)
        let pane = try #require(window.newMessage?.pane)
        #expect(!window.split.isRightCardShown)
        pane.onRequest?(.cancel)
        if throughSearch {
            #expect(window.search?.isOpen == true)
            window.perform(.back)
        }
        for event in keys { shell.sendEvent(event) }
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: open.rooms[0]) { _ in true }
        let channel = window.pane.composer?.textView.string
        await open.close()

        #expect(sent?.content["body"] == "Print at 10?")
        #expect(sent?.thread == .thread(root: Self.root))
        #expect(channel == "")
    }

    /// A paste may be offered as a key equivalent while the old box still has focus. A later
    /// clipboard change must never substitute different content into a reply.
    @Test(arguments: [false, true], [false, true])
    func pasteAcrossAThreadHandoffUsesOnlyTheIntendedContents(changed: Bool, returning: Bool) async throws {
        let open = try await Self.launch(replies: 2)
        try await Self.openFromRepliesBar(open)
        let shell = try #require(open.window.window as? ShellWindow)
        let main = try #require(open.window.pane.composer)
        let reply = try #require(open.window.threadCard.composer)
        let draft = try #require(reply.draftKey)
        await open.scene.settle { reply.draftRestored }
        let board = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        main.textView.pasteboardForReading = { board }
        reply.textView.pasteboardForReading = { board }
        board.clearContents()
        try #require(board.setString("paper", forType: .string))
        try #require(shell.makeFirstResponder(main.textView))
        let pending = ReturningComposer(navigation: 1, draft: draft, reply: returning ? nil : reply.textView)
        shell.returningComposer = pending
        let paste = try ComposerFocusRealWindowTests.key("v", shell, modifiers: .command, code: 9)

        let held = shell.performKeyEquivalent(with: paste)
        if changed {
            board.clearContents()
            try #require(board.setString("other", forType: .string))
        }
        try #require(shell.makeFirstResponder(reply.textView))
        pending.resume(in: shell, composer: reply)
        let channel = main.textView.string
        let response = reply.textView.string
        await open.close()

        #expect(held)
        #expect(channel.isEmpty)
        #expect(response == (changed ? "" : "paper"))
    }

    @Test func closingAReplyReturnsFormattingToTheEmptyRoomEditor() async throws {
        let open = try await Self.launch()
        let controller = open.window
        try await open.showRoomWithRows(open.rooms[0])
        let shell = try #require(controller.window as? ShellWindow)
        let editor = try #require(controller.pane.composer?.textView)
        try #require(editor.string.isEmpty && shell.makeFirstResponder(editor))
        let key = TimelineKey(account: open.session.surface.key, room: open.rooms[0], thread: .main)
        controller.openThread(Self.root, in: key)
        await open.scene.settle { Self.cardIsOpen(open) }
        try #require(shell.firstResponder === controller.threadCard.composer?.textView)
        controller.closeThread()
        let bold = try ComposerFocusRealWindowTests.key("b", shell, modifiers: .command, code: 11)
        let accepted = shell.performKeyEquivalent(with: bold)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("a", shell, code: 0))
        let written = editor.document
        await open.close()
        #expect(accepted)
        #expect(written == RichDocument(blocks: [.paragraph([.styled(.bold, [.text("a")])])]))
    }

    @Test(arguments: [false, true])
    func closingAThreadResumesTheInterruptedSentenceAtItsInsertionPoint(byKeyboard: Bool) async throws {
        let open = try await Self.launch()
        let controller = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let shell = try #require(controller.window as? ShellWindow)
        let field = try #require(controller.pane.composer?.textView)
        try #require(shell.makeFirstResponder(field))
        field.insertText("Theblue one", replacementRange: field.selectedRange())
        field.setSelectedRange(NSRange(location: 3, length: 0))
        let key = TimelineKey(account: open.session.surface.key, room: room, thread: .main)
        controller.openThread(Self.root, in: key)
        await open.scene.settle { Self.cardIsOpen(open) }
        try #require(shell.firstResponder === controller.threadCard.composer?.textView)

        if byKeyboard {
            let escape = try ComposerFocusRealWindowTests.key("\u{1b}", shell, code: 53)
            shell.sendEvent(escape)
            shell.sendEvent(escape)
            shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, modifiers: .shift, code: 36))
        } else {
            controller.closeThread()
            shell.sendEvent(try ComposerFocusRealWindowTests.key(" ", shell, code: 49))
        }
        let resumed = field.string
        await open.close()
        #expect(resumed == (byKeyboard ? "The\nblue one" : "The blue one"))
    }

    @Test func selectAllAndImmediateTypingReplaceOnlyTheOpeningReply() async throws {
        let open = try await Self.launch()
        try await Self.openFromRepliesBar(open)
        let shell = try #require(open.window.window as? ShellWindow)
        let room = try #require(open.window.pane.composer?.textView)
        let reply = try #require(open.window.threadCard.composer)
        let key = try #require(reply.draftKey)
        await open.scene.settle { reply.draftRestored }
        reply.textView.insertText("first", replacementRange: reply.textView.selectedRange())
        try #require(shell.makeFirstResponder(room))
        room.insertText("keep", replacementRange: room.selectedRange())
        let caret = room.selectedRange()
        let handoff = ReturningComposer(navigation: 1, draft: key, reply: reply.textView)
        shell.returningComposer = handoff

        let select = try ComposerFocusRealWindowTests.key("a", shell, modifiers: .command, code: 0)
        let held = shell.performKeyEquivalent(with: select)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("2", shell, code: 19))
        try #require(shell.makeFirstResponder(reply.textView))
        handoff.resume(in: shell, composer: reply)
        let kept = room.string == "keep" && room.selectedRange() == caret
        let replacement = reply.textView.string
        await open.close()
        #expect(held && kept)
        #expect(replacement == "2")
    }

    /// The replies bar opens the card with focus in its composer and the root above the reply; Escape in the composer
    /// gives focus to the card's timeline, Escape there closes the card, and focus returns to the conversation.
    @Test(arguments: [true, false])
    func repliesBarOpensTheCardAndEscapeClosesIt(fromTimeline: Bool) async throws {
        let open = try await Self.launch()
        try await Self.openFromRepliesBar(open, fromTimeline: fromTimeline)
        let window = open.window
        let card = window.threadCard
        let opened = Self.cardIsOpen(open)
        let focusInComposer = window.window?.firstResponder === card.composer?.textView
        let rows = card.timeline.displayed.map(\.id)
        window.window?.layoutIfNeeded()
        if !window.split.rightCardStacked {
            let room = window.header.convert(window.header.bounds, to: nil)
            let reply = card.header.convert(card.header.bounds, to: nil)
            #expect(abs(room.maxY - reply.maxY) <= 1)
            #expect(!room.intersects(reply))
        }

        card.composer?.textView.doCommand(by: Self.cancel)
        let focusAfterFirstEscape = window.window?.firstResponder === card.timeline.table
        _ = card.timeline.table.tryToPerform(Self.cancel, with: nil)
        let gone = Self.cardIsGone(open)
        let original: NSView? = fromTimeline ? window.timeline.table : window.pane.composer?.textView
        let focusAfterClose = original != nil && window.window?.firstResponder === original
        await open.close()

        #expect(opened)
        #expect(focusInComposer)
        #expect(rows.first == .item(.event(Self.root)))
        #expect(rows.filter { $0 == .item(.event(Self.root)) }.count == 1)
        #expect(rows.contains(.item(.event(Self.reply))))
        #expect(focusAfterFirstEscape)
        #expect(gone)
        #expect(focusAfterClose)
    }

    /// The card names the thread's own room: opened from the room shown, the name its header shows; opened while
    /// another room's header is still up, never that other room's name (the card once named the previous room).
    @Test func cardNamesTheThreadsOwnRoom() async throws {
        let open = try await Self.launch()
        try await Self.openFromRepliesBar(open)
        let shownName = open.window.header.content?.name
        let named = open.window.threadCard.content?.roomName
        open.window.closeThread()
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[1] }
        let otherName = open.window.header.content?.name
        let account = try #require(open.window.session?.surface.key)

        open.window.openThread(Self.root, in: TimelineKey(account: account, room: open.rooms[0], thread: .main))
        let whileOther = open.window.threadCard.content?.roomName
        await open.close()

        #expect(named == shownName)
        #expect(named?.isEmpty == false)
        #expect(otherName != nil)
        #expect(whileOther != otherName)
    }

    /// The thread card's header takes its room's kind from the conversation header's: a number sign for a public room,
    /// the padlock for a private one, and no glyph for a one-to-one conversation (Slack never puts a padlock on a DM) or
    /// while the room's kind is not known yet.
    @Test func threadKindFollowsTheConversationHeader() {
        let headers: [HeaderKind?] = [.publicRoom, .privateRoom, .person(.person("@ava:fabric.test")), nil]

        let kinds = headers.map { MainWindowController.threadKind($0) }

        #expect(kinds == [.channel, .privateRoom, .directMessage, .unknown])
    }

    /// A thread requested before its room's facts are read names its room in the first frame with its root (3.7.1: the header
    /// never names a conversation other than the one shown, so it names the new room from its list row while the facts
    /// are read): the card takes that name, keeps the name and kind the header shows once the facts are read, and its
    /// header gives the name to VoiceOver.
    @Test func cardTakesTheRoomsNameFromTheHeaderAtOnce() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let key = try #require(open.window.timeline.model?.key)
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[1] }

        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.openThread(Self.root, in: key)
        var firstRoot: EventId?
        var before: String?
        await open.scene.settle {
            guard open.window.split.isRightCardShown else { return false }
            before = open.window.threadCard.content?.roomName
            firstRoot = open.window.threadCard.timeline.displayed.first?.shownEvent
            return true
        }
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[0] }
        let header = open.window.header.content
        let named = open.window.threadCard.content
        let spoken = open.window.threadCard.header.accessibilityValue() as? String
        await open.close()

        #expect(before == "Room 0")
        #expect(firstRoot == Self.root)
        #expect(named?.roomName == header?.name && header?.name == "Room 0")
        #expect(named?.kind == (header?.kind == .publicRoom ? .channel : .privateRoom))
        #expect(spoken == header?.name)
    }

    /// Reply in Thread on the selected root opens the card; its composer sends a thread message of the root and the card
    /// stays open. With focus in the card, ⇧⌘R is disabled and ⌘R on the card's selected reply starts a reply in the
    /// card's composer, never the conversation's, which sends an `m.thread` reply naming the reply with
    /// `is_falling_back` false, ends reply mode and keeps the card open.
    @Test func cardComposerSendsIntoTheThreadAndReplyStaysInIt() async throws {
        let open = try await Self.launch()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let window = open.window
        let rootRow = try #require(window.timeline.displayed.firstIndex { $0.id == .item(.event(Self.root)) })
        window.timeline.table.selectRowIndexes(IndexSet(integer: rootRow), byExtendingSelection: false)
        await open.scene.settled { window.perform(.replyInThread) }
        await open.scene.settle { window.threadCard.timeline.displayed.count >= 2 }
        let composer = try #require(window.threadCard.composer)

        await Self.send("see you there", in: composer, open: open)
        let threadMessage = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { $0.content["body"] == "see you there" }
        let openAfterSend = Self.cardIsOpen(open)
        let card = window.threadCard.timeline
        window.window?.makeFirstResponder(card.table)
        let replyRow = try #require(card.displayed.firstIndex { $0.id == .item(.event(Self.reply)) })
        card.table.selectRowIndexes(IndexSet(integer: replyRow), byExtendingSelection: false)
        let threadCommandInCard = window.canPerform(.replyInThread)
        window.perform(.reply)
        let cardReplyState = composer.replyState
        let mainReplyState = window.pane.composer?.replyState
        await Self.send("the cafe it is", in: composer, open: open)
        let answer = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { $0.content["body"] == "the cafe it is" }
        // Input held for the first echo can start the second submission after
        // the first drain. Its outgoing row precedes the composer's completion.
        await open.scene.settled { await composer.sendsSettled() }
        let replyStateAfterSend = composer.replyState
        let openAfterReply = Self.cardIsOpen(open)
        await open.close()

        #expect(threadMessage?.thread == .thread(root: Self.root))
        #expect(ThreadComposerCompositionTests.relation(of: threadMessage)?["rel_type"] == "m.thread")
        #expect(ThreadComposerCompositionTests.relation(of: threadMessage)?["event_id"] == .string(Self.root.rawValue))
        #expect(openAfterSend)
        #expect(!threadCommandInCard)
        #expect(cardReplyState == .replyingOrEditing)
        #expect(mainReplyState == ReplyState.none)
        #expect(ThreadComposerCompositionTests.relation(of: answer)?["rel_type"] == "m.thread")
        #expect(ThreadComposerCompositionTests.relation(of: answer)?["event_id"] == .string(Self.root.rawValue))
        #expect(ThreadComposerCompositionTests.relation(of: answer)?["is_falling_back"] == false)
        #expect(ThreadComposerCompositionTests.relation(of: answer)?["m.in_reply_to"] == ["event_id": .string(Self.reply.rawValue)])
        #expect(replyStateAfterSend == ReplyState.none)
        #expect(openAfterReply)
    }

    /// A key typed while the card's timeline has focus lands in the card's composer, which takes focus; the
    /// conversation's composer stays empty.
    @Test func typingInTheCardsTimelineLandsInItsComposer() async throws {
        let open = try await Self.launch()
        try await Self.openFromRepliesBar(open)
        let window = open.window
        let card = window.threadCard
        let nsWindow = try #require(window.window as? ShellWindow)
        nsWindow.makeFirstResponder(card.timeline.table)
        nsWindow.sendEvent(try ComposerFocusRealWindowTests.key("k", nsWindow, code: 40))
        let cardText = card.composer?.textView.string
        let mainText = window.pane.composer?.textView.string
        let focus = nsWindow.firstResponder === card.composer?.textView
        await open.close()

        #expect(cardText == "k")
        #expect(mainText == "")
        #expect(focus)
    }

    /// Choosing another conversation closes the card; so does showing a status in place of the account, with no header
    /// left in the right card's slot and no thread kept alive.
    @Test func anotherConversationOrAStatusClosesTheCard() async throws {
        let open = try await Self.launch()
        try await Self.openFromRepliesBar(open)
        let openedFirst = Self.cardIsOpen(open)

        await open.openRoom(open.rooms[1])
        let goneAfterSwitch = Self.cardIsGone(open)
        try await Self.openFromRepliesBar(open)
        let openedAgain = Self.cardIsOpen(open)
        open.window.showStatus("Signed out")
        let goneAfterStatus = Self.cardIsGone(open)
        await open.close()

        #expect(openedFirst)
        #expect(goneAfterSwitch)
        #expect(openedAgain)
        #expect(goneAfterStatus)
    }

    /// With the root scrolled out of the conversation by later messages, a click on the root's time in the thread card
    /// (C54, Slack's "Open in channel") shows the root in the conversation card again, and the thread card stays open
    /// beside it. A reply's time is no link.
    @Test func rootTimeShowsTheRootInTheConversation() async throws {
        let open = try await Self.launch(laterMessages: 60)
        try await Self.openFromRepliesBar(open)
        let conversation = open.window.timeline
        conversation.view.layoutSubtreeIfNeeded()
        let shownBefore = conversation.showsTop(of: .item(.event(Self.root)))
        let card = open.window.threadCard.timeline
        card.view.layoutSubtreeIfNeeded()
        let rootIndex = try #require(card.displayed.firstIndex { $0.id == .item(.event(Self.root)) })
        let replyIndex = try #require(card.displayed.firstIndex { $0.shownEvent != nil && $0.shownEvent != Self.root })
        let rootRow = try #require(card.table.rowView(atRow: rootIndex, makeIfNecessary: true) as? TimelineRowView)
        let replyRow = try #require(card.table.rowView(atRow: replyIndex, makeIfNecessary: true) as? TimelineRowView)
        let time = rootRow.timeLink
        let linked = time.onActivate != nil && !time.isHidden
        let replyLinked = replyRow.timeLink.onActivate != nil

        time.onActivate?()
        await open.scene.settle { conversation.isAnimatingMessageLanding || conversation.searchJump?.event == Self.root }
        if conversation.isAnimatingMessageLanding {
            await open.scene.time.advance(by: MotionToken.standard.duration)
        }
        await open.scene.settle { !conversation.isAnimatingMessageLanding && conversation.showsTop(of: .item(.event(Self.root))) }
        conversation.view.layoutSubtreeIfNeeded()
        let shownAfter = conversation.showsTop(of: .item(.event(Self.root)))
        let cardOpen = Self.cardIsOpen(open)
        await open.close()

        #expect(linked)
        #expect(!replyLinked)
        #expect(!shownBefore)
        #expect(shownAfter)
        #expect(cardOpen)
    }

    /// At the newest replies the header identifies the question and still offers its menu.
    @Test func moreOpensTheRootsMenuWithTheRootScrolledAway() async throws {
        let open = try await Self.launch(replies: 40)
        try await Self.openFromRepliesBar(open, rows: 41)
        let card = open.window.threadCard.timeline
        card.view.layoutSubtreeIfNeeded()
        let rootVisible = card.table.visibleRect.intersects(card.table.rect(ofRow: 0))
        let header = open.window.threadCard.header
        header.layoutSubtreeIfNeeded()
        let subject = header.subject.isHidden ? nil : header.subject.stringValue
        let actions = [header.title.frame, header.more.frame, header.close.frame]
        let menu = open.window.threadRootMenu()
        card.table.scrollRowToVisible(0)
        header.layoutSubtreeIfNeeded()
        let repeatsVisibleRoot = !header.subject.isHidden
        let actionsAtTop = [header.title.frame, header.more.frame, header.close.frame]
        await open.close()

        #expect(!rootVisible)
        #expect(subject == "where should we meet?")
        #expect(!repeatsVisibleRoot)
        #expect(actionsAtTop == actions)
        #expect(menu?.items.contains { $0.title == "Reply" } == true)
    }

    /// Alice answers her own message and Carol's; the account blocked Carol: the reply to Alice offers Show Original to
    /// VoiceOver, the reply to Carol does not (its click leads nowhere by the same rule).
    @Test func replyToABlockedSenderLeadsNowhere() async throws {
        let room = try RoomId("!room0:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        var carolMessage = SceneMessage.text("$carol:fabric.test", in: room, body: "a secret", at: 1_700_000_110_000)
        carolMessage.sender = carol
        let messages = [
            SceneMessage.text("$alice:fabric.test", in: room, body: "lunch?", at: 1_700_000_100_000), carolMessage,
            Self.richReply("$toAlice:fabric.test", to: "$alice:fabric.test", in: room, at: 1_700_000_120_000),
            Self.richReply("$toCarol:fabric.test", to: "$carol:fabric.test", in: room, at: 1_700_000_130_000),
        ]
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], extra: messages) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{"@carol:fabric.test":{}}}"#, in: account.key)
        }
        try await open.showRoomWithRows(room)
        let timeline = open.window.timeline

        let toAlice = try Self.rowView(of: "$toAlice:fabric.test", in: timeline)
        let toCarol = try Self.rowView(of: "$toCarol:fabric.test", in: timeline)
        let aliceActions = toAlice.accessibilityCustomActions()?.map(\.name) ?? []
        let carolActions = toCarol.accessibilityCustomActions()?.map(\.name) ?? []
        await open.close()

        #expect(aliceActions.contains("Show Original"))
        #expect(!carolActions.contains("Show Original"))
        #expect(carolActions.contains("Reply"))
    }

    /// Alice's rich reply to `target`.
    static func richReply(_ id: String, to target: String, in room: RoomId, at timestamp: Int64) -> SceneMessage {
        SceneMessage(
            room: room, id: id, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"\#(target)"}}}"#, timestamp: timestamp)
    }

    static func rowView(of event: String, in timeline: TimelineViewController) throws -> TimelineRowView {
        let id = TimelineRowID.item(.event(try EventId(event)))
        let index = try #require(timeline.displayed.firstIndex { $0.id == id })
        return try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
    }
}
