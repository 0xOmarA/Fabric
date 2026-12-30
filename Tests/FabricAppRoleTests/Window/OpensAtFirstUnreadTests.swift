import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import FabricUI
import Testing

/// R10 (owner 2026-11-17: "no way to see where the unread messages start"): a conversation chosen in the list while it
/// has unread messages opens at the first of them, under the New line at the top of the transcript, as Slack opens a
/// channel; a conversation with nothing unread opens at its newest message, as before. A message sent from there shows
/// at the newest end at once, as Slack does. Every update the list applies is judged (`TimelineViewController.onApplied`),
/// not only the one standing when the test looks: a person sees each of them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OpensAtFirstUnreadTests {
    enum Conversation { case channel, direct, answeredDirect }

    enum ListChoice: CaseIterable { case read, unread, rememberedDM }

    @Test(arguments: ListChoice.allCases, [false, true])
    func keepingTheKeyboardInTheListDoesNotResumeAnUnrelatedMessage(choice: ListChoice, immediately: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(Self.other)
        await open.scene.settled { controller.perform(.directMessages) }
        await open.scene.settle { open.session.shownRoom == Self.room && controller.pane.composer?.draftRestored == true }
        let first = try #require(controller.pane.composer?.textView)
        first.insertText("Confirm the price", replacementRange: first.selectedRange())
        await open.scene.settled { controller.perform(.home) }
        await open.scene.settle { open.session.shownRoom == Self.other && open.session.list.scope == .account }
        if choice != .read {
            let question = SceneMessage.text("$question:fabric.test", in: Self.room, body: "Ready?", at: 1_700_000_400_000)
            try await Self.commitUnread(in: open, messages: [question])
        }
        try #require(shell.makeFirstResponder(open.session.list.table))
        if choice == .rememberedDM {
            controller.perform(.directMessages)
        } else {
            open.session.openFromConversationList(Self.room, origin: .selection)
        }
        if !immediately {
            await open.scene.settle { open.session.shownRoom == Self.room && controller.pane.composer?.draftRestored == true }
            #expect(shell.firstResponder === open.session.list.table)
        }
        shell.sendEvent(try ComposerFocusRealWindowTests.key("y", shell, code: 16))
        await open.scene.settle { open.session.shownRoom == Self.room && controller.pane.composer?.draftRestored == true && shell.returningComposer == nil }
        let response = controller.pane.composer?.textView.string
        let earlier = controller.pane.composerSurface.noticeRow.sentence.stringValue
        await open.close()
        #expect(response == "y")
        #expect(earlier.contains("Confirm the price"))
    }

    enum Question: CaseIterable { case unread, preview, search }

    @Test(arguments: Question.allCases)
    func answeringAQuestionElsewhereKeepsTheSavedNoteSeparate(route: Question) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        try await open.showRoomWithRows(Self.room)
        let previous = try #require(controller.pane.composer)
        await open.scene.settle { previous.draftRestored }
        previous.textView.insertText("Tomorrow", replacementRange: previous.textView.selectedRange())
        try await open.showRoomWithRows(Self.other)
        let event = try EventId("$table:fabric.test")
        try await Self.commitUnread(in: open, messages: [
            SceneMessage.text(event.rawValue, in: Self.room, body: "Coffee?", at: 1_700_000_400_000)
        ])
        switch route {
        case .unread:
            controller.router.perform(.showAllUnreads, sender: nil)
            let list = try #require(controller.unreadsList)
            await open.scene.settle { list.entries.contains { UnreadsViewCompositionTests.line($0) == event.rawValue } }
            let row = try #require(list.entries.firstIndex { UnreadsViewCompositionTests.line($0) == event.rawValue })
            list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            list.table.keyDown(with: try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        case .preview, .search:
            let search = try #require(controller.search)
            await open.scene.settled { search.search(for: "coffee") }
            await open.scene.settle { search.page.cards.contains { $0.result.record.event == event } }
            search.page.choose(event)
            if route == .preview {
                await open.scene.settle { controller.timeline.searchJump?.event == event && controller.pane.composer?.draftRestored == true }
            }
            search.page.commitChosen()
        }
        window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
        await open.scene.settle { open.session.shownRoom == Self.room && window.returningComposer == nil && controller.pane.composer?.draftRestored == true }
        let editor = try #require(controller.pane.composer?.textView)
        #expect(editor.string == "y")
        #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("Tomorrow"))
        #expect(window.firstResponder === editor)
        await open.close()
    }

    @Test(arguments: [false, true], [Conversation.channel, .direct, .answeredDirect])
    func choosingAConversationLeavesThePreviousDraftIntact(switcher: Bool, kind: Conversation) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            if kind != .channel {
                try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
            }
        }
        let window = try #require(open.window.window as? ShellWindow)
        try await open.showRoomWithRows(Self.room)
        let note = try #require(open.window.pane.composer)
        await open.scene.settle { note.draftRestored }
        note.textView.insertText("Check the budget first.", replacementRange: note.textView.selectedRange())
        try await open.showRoomWithRows(Self.other)
        try await Self.commitUnread(in: open, messages: [
            SceneMessage.text("$gate:fabric.test", in: Self.room, body: "Can I come in?", at: 1_700_000_400_000)
        ])
        await open.scene.settle { Self.counted(open, Self.room) }
        if kind == .answeredDirect {
            // Forwarding a message to Alice without opening her DM also
            // clears her badge. It doesn't make this a draft selection.
            try await Self.commitUnread(in: open, messages: [
                SceneMessage.ownText("$forward:fabric.test", in: Self.room, body: "Here is the schedule.", at: 1_700_000_401_000)
            ])
            await open.scene.settle { !Self.counted(open, Self.room) }
        }
        if switcher {
            let picked = SearchConversation(room: Self.room, name: "Alice", mark: kind == .channel ? .privateRoom : .person(AppScene.alice), line: .members(2),
                                            membership: .joined, encrypted: false)
            open.window.searchField.onOpenConversation(picked, "", false)
        } else {
            open.session.openFromConversationList(Self.room, origin: .pointer)
        }
        await open.scene.settle { open.session.shownRoom == Self.room && open.window.pane.composer?.draftRestored == true && window.returningComposer == nil }
        let editor = try #require(open.window.pane.composer?.textView)
        #expect(editor.string.isEmpty)
        editor.insertText("Yes", replacementRange: editor.selectedRange())
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: Self.room) { _ in true }
        #expect(sent?.content["body"] == "Yes")
        try await open.showRoomWithRows(Self.other)
        try await open.showRoomWithRows(Self.room)
        await open.scene.settle { open.window.pane.composer?.draftRestored == true }
        #expect(open.window.pane.composer?.textView.string == "Check the budget first.")
        await open.close()
    }

    /// A heading can start with Command-B before the new conversation is on
    /// screen. The saved note must have the same protection as for plain text.
    @Test(arguments: [false, true])
    func startingWithAHeadingKeepsTheUnfinishedMessageSeparate(selectAll: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        let shell = try #require(open.window.window as? ShellWindow)
        try await open.showRoomWithRows(Self.room)
        let writer = try #require(open.window.pane.composer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("Check costs first.", replacementRange: writer.textView.selectedRange())
        try await open.showRoomWithRows(Self.other)
        try await Self.commitUnread(in: open, messages: [
            SceneMessage.text("$doors:fabric.test", in: Self.room, body: "Opening hours?", at: 1_700_000_400_000)
        ])
        open.session.openFromConversationList(Self.room, origin: .pointer)
        if selectAll {
            let select = try ComposerFocusRealWindowTests.key("a", shell, modifiers: .command, code: 0)
            #expect(shell.performKeyEquivalent(with: select))
        }
        let bold = try ComposerFocusRealWindowTests.key("b", shell, modifiers: .command, code: 11)
        #expect(shell.performKeyEquivalent(with: bold))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("9", shell, code: 25))
        await open.commandsSettled()
        let result = open.window.pane.composer?.textView.document
        let earlier = open.window.pane.composerSurface.noticeRow.sentence.stringValue
        await open.close()
        #expect(result == RichDocument(blocks: [.paragraph([.styled(.bold, [.text("9")])])]))
        #expect(earlier.contains("Check costs first."))
    }

    /// A cold navigation can still be reading its local snapshot when the next
    /// character arrives. It belongs only in the room the person just opened.
    @Test(arguments: [OpenOrigin.keyboard, .pointer])
    func typingDuringNavigationOnlyChangesTheDestinationDraft(origin: OpenOrigin) async throws {
        let open = try await OpenWindow.launch(rooms: 9, messages: 3)
        await open.waitUntilOwned()
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other && open.session.list.displayed.count == 9 }
        _ = await open.scene.rest()
        // A nearby room may already have a prepared page. Choose a cold sibling.
        let list = open.session.list
        let destination = try #require(open.rooms.first {
            $0 != Self.other && $0 != Self.room && !list.nearbyConversations.contains($0) && Self.counted(open, $0)
        })
        let shell = try #require(open.window.window as? ShellWindow)
        let prior = try #require(open.window.pane.composer)
        let previous = prior.textView.string
        open.session.openFromConversationList(destination, origin: origin)
        #expect(open.session.shownRoom == Self.other)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("h", shell))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("i", shell))
        await open.scene.settle { open.session.shownRoom == destination }
        _ = await open.scene.rest()
        #expect(prior.textView.string == previous)
        #expect(open.window.pane.composer?.textView.string == "hi")
        await open.close()
    }

    @Test func selectingAnUnreadConversationClearsItEvenWhenImmediatelyLeaving() async throws {
        let open = try await Self.launchWithThreePagesUnread()
        await open.waitUntilOwned()

        open.session.openFromConversationList(Self.room, origin: .pointer)
        let immediate = open.session.listModel.presentedItems.first { $0.id == Self.room }?.badge
        open.session.open(Self.other, origin: .keyboard)
        let committed = await open.scene.settleEnding {
            open.session.listModel.content.items.first { $0.id == Self.room }?.badge == RoomBadge.none
        }
        let stayedInOtherRoom = open.session.shownRoom == Self.other
        await open.close()

        #expect(immediate == RoomBadge.none)
        #expect(committed == .held)
        #expect(stayedInOtherRoom)
    }

    /// The account read the conversation up to its own message; Alice then wrote 330 more, over three pages. Chosen in
    /// the list, every update the transcript applies from the first that shows the conversation has the New line at
    /// the top, the first unread message on screen under it at the same place, and the newest message off screen; the
    /// opening moves no read position (the list still counts the conversation unread).
    @Test func aConversationWithThreePagesOfUnreadOpensAtTheFirstUnreadUnderTheNewLine() async throws {
        let open = try await Self.launchWithThreePagesUnread()
        let recorder = Recorder(open: open, room: Self.room)
        open.window.timeline.onApplied = { recorder.record() }

        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { recorder.updates.last?.lineAtTop == true }
        _ = await open.scene.rest()
        let updates = recorder.updates
        let stillUnread = Self.counted(open, Self.room)
        await open.close()

        #expect(!updates.isEmpty)
        #expect(updates.allSatisfy { $0.lineAtTop }, "\(updates)")
        #expect(updates.allSatisfy { $0.firstOffset != nil }, "\(updates)")
        #expect(Set(updates.compactMap { $0.firstOffset.map { Int($0.rounded()) } }).count == 1, "the first unread message moved: \(updates)")
        #expect(updates.allSatisfy { !$0.newestShown }, "\(updates)")
        #expect(stillUnread)
    }

    /// The store can have unread messages while the sidebar still shows its previous page.
    @Test(arguments: [false, true])
    func openingReadsTheUnreadAnchorBeforeTheSidebarRefreshes(previouslyShown: Bool) async throws {
        let read = SceneMessage.ownText("$read:fabric.test", in: Self.room, body: "where I stopped", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: [read])
        await open.waitUntilOwned()
        if previouslyShown {
            let lastRead = TimelineRowID.item(.event(try EventId("$read:fabric.test")))
            open.session.show(Self.room, anchor: .liveEnd, thread: .main)
            await open.scene.settle { open.window.timeline.displayed.contains { $0.id == lastRead } }
        }
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()
        let recorder = Recorder(open: open, room: Self.room)
        open.window.timeline.onApplied = { recorder.record() }
        try await Self.commitUnread(in: open)
        let sidebarHasPreviousPage = open.session.listModel.content.items.first { $0.id == Self.room }?.badge == RoomBadge.none

        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { !recorder.updates.isEmpty }
        _ = await open.scene.rest()
        let updates = recorder.updates
        await open.close()

        #expect(sidebarHasPreviousPage)
        #expect(!updates.isEmpty)
        #expect(updates.allSatisfy { $0.lineAtTop && $0.firstOffset != nil && !$0.newestShown }, "\(updates)")
    }

    /// The first page draws before sync delivers the unread events and their marker.
    @Test func aColdOpeningLandsWhenUnreadArrivesAfterItsFirstDraw() async throws {
        let read = SceneMessage.ownText("$read:fabric.test", in: Self.room, body: "where I stopped", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: [read])
        await open.waitUntilOwned()
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()
        let timeline = open.window.timeline
        let recorder = Recorder(open: open, room: Self.room)
        timeline.onApplied = { recorder.record() }
        let readRow = TimelineRowID.item(.event(try EventId("$read:fabric.test")))
        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { timeline.showsTop(of: readRow) && !recorder.updates.isEmpty }
        _ = await open.scene.rest()
        let opening = try #require(timeline.model)
        let firstAnchor = opening.anchor
        let drawsWithoutUnread = recorder.updates

        try await Self.commitUnread(in: open)
        await open.scene.settle { timeline.displayed.contains { $0.content == .readMarker || $0.id == Self.newest } }
        _ = await open.scene.rest()
        let afterArrival = Array(recorder.updates.dropFirst(drawsWithoutUnread.count))
        let arrivedAnchor = opening.anchor
        await open.close()

        #expect(firstAnchor == .liveEnd)
        #expect(!drawsWithoutUnread.isEmpty && drawsWithoutUnread.allSatisfy { !$0.lineAtTop && $0.firstOffset == nil })
        #expect(arrivedAnchor == .readPosition)
        #expect(!afterArrival.isEmpty)
        #expect(afterArrival.allSatisfy { $0.lineAtTop && $0.firstOffset != nil && !$0.newestShown }, "\(afterArrival)")
    }

    /// Unread messages sent after the first draw are live arrivals for the open conversation.
    @Test func liveArrivalsKeepTheEstablishedEndOfAColdConversation() async throws {
        let read = SceneMessage.ownText("$read:fabric.test", in: Self.room, body: "where I stopped", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: [read])
        await open.waitUntilOwned()
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()
        let timeline = open.window.timeline
        let readRow = TimelineRowID.item(.event(try EventId("$read:fabric.test")))
        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { timeline.showsTop(of: readRow) }
        let opening = try #require(timeline.model)
        let before = opening.anchor
        let sentAfterOpening = SystemEchoClock().now().advanced(by: .seconds(1)).milliseconds
        let arrivals = (0..<60).map { index in
            SceneMessage.text("$live\(index):fabric.test", in: Self.room, body: "new since opening \(index)", at: sentAfterOpening + Int64(index))
        }
        let first = TimelineRowID.item(.event(try EventId("$live0:fabric.test")))
        let newest = TimelineRowID.item(.event(try EventId("$live59:fabric.test")))

        try await Self.commitUnread(in: open, messages: arrivals)
        await open.scene.settle {
            timeline.displayed.contains { $0.id == newest } && timeline.displayed.contains { $0.content == .readMarker }
        }
        _ = await open.scene.rest()
        let after = opening.anchor
        let firstShown = timeline.showsTop(of: first)
        let newestShown = timeline.showsTop(of: newest)
        await open.close()

        #expect(before == .liveEnd && after == .liveEnd)
        #expect(newestShown && !firstShown)
    }

    /// Scrolling or typing takes the reading position before the late unread page arrives.
    @Test(arguments: [OpeningActivity.scroll, .type])
    func lateUnreadDoesNotTakeOverAfterTheReaderActs(_ activity: OpeningActivity) async throws {
        let read = (0..<40).map { index in
            SceneMessage.ownText("$already\(index):fabric.test", in: Self.room, body: "already read \(index)", at: 1_700_000_100_000 + Int64(index))
        }
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: read)
        await open.waitUntilOwned()
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()
        let timeline = open.window.timeline
        let oldest = TimelineRowID.item(.event(try EventId("$already0:fabric.test")))
        let newest = TimelineRowID.item(.event(try EventId("$already39:fabric.test")))
        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { timeline.showsTop(of: newest) }
        _ = await open.scene.rest()
        let opening = try #require(timeline.model)
        let oldestWasOffscreen = !timeline.showsTop(of: oldest)

        let acted: Bool
        switch activity {
        case .scroll:
            acted = timeline.scrollToTop(of: oldest) && timeline.showsTop(of: oldest)
        case .type:
            let composer = try #require(open.window.pane.composer)
            composer.textView.insertText("draft", replacementRange: NSRange(location: 0, length: 0))
            acted = composer.textView.string == "draft"
        }
        try await Self.commitUnread(in: open)
        await open.scene.settle { timeline.displayed.contains { $0.id == Self.newest || $0.id == Self.first } }
        _ = await open.scene.rest()
        let arrivedAnchor = opening.anchor
        let movedToUnread = timeline.showsTop(of: Self.first)
        await open.close()

        #expect(oldestWasOffscreen)
        #expect(acted)
        #expect(arrivedAnchor == .liveEnd)
        #expect(!movedToUnread)
    }

    /// What the reader did before the first unread page arrived.
    enum OpeningActivity: Sendable {
        /// Scrolled the conversation.
        case scroll
        /// Typed a draft in the composer.
        case type
    }

    /// A page can contain the live end while the viewport is still at the first unread message.
    @Test func anUnreadOpeningFollowsTheLiveEndOnceTheReaderReachesIt() async throws {
        let read = SceneMessage.ownText("$read:fabric.test", in: Self.room, body: "where I stopped", at: 1_700_000_100_000)
        let unread = 50
        let newest = TimelineRowID.item(.event(try EventId("$u\(unread - 1):fabric.test")))
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: [read] + Array(Self.unreadMessages.prefix(unread)))
        await open.waitUntilOwned()
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()

        open.session.open(Self.room, origin: .keyboard)
        let timeline = open.window.timeline
        await open.scene.settle { timeline.displayed.contains { $0.id == newest } }
        let model = try #require(timeline.model)
        let reachedByThePage = model.reachesLiveEnd
        let openingAnchor = model.anchor
        let firstWasShown = timeline.showsTop(of: Self.first)
        let newestWasShown = timeline.showsTop(of: newest)
        let scrolled = timeline.scrollToTop(of: newest)
        let afterScroll = model.anchor
        await open.close()

        #expect(reachedByThePage)
        #expect(openingAnchor == .readPosition)
        #expect(firstWasShown && !newestWasShown)
        #expect(scrolled)
        #expect(afterScroll == .liveEnd)
    }

    /// After landing at the first of 330 unread messages, a reply sent from the composer shows at the newest end: from
    /// the first update that shows it, it is the one own message of the list, its last message, on screen, in every
    /// update, and no row kept from one update to the next is given a new view.
    @Test func aReplySentAfterLandingShowsOnceAtTheNewestEnd() async throws {
        let open = try await Self.launchWithThreePagesUnread()
        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { open.window.timeline.displayed.contains { $0.content == .readMarker } }
        _ = await open.scene.rest()
        let composer = try #require(open.window.pane.composer)
        let recorder = Recorder(open: open, room: Self.room)
        open.window.timeline.onApplied = { recorder.record() }

        composer.textView.setDocument(RichDocument(blocks: [.paragraph([.text(UserText("my reply"))])]))
        composer.send()
        await open.scene.settled { await composer.sendsSettled() }
        await open.scene.settle { recorder.updates.last?.ownRows == 1 }
        _ = await open.scene.rest()
        let updates = recorder.updates
        let showing = updates.drop { $0.ownRows == 0 }
        await open.close()

        #expect(!showing.isEmpty, "\(updates)")
        #expect(showing.allSatisfy { $0.ownRows == 1 && $0.ownIsLast && $0.ownShown }, "\(updates)")
        #expect(showing.allSatisfy { $0.newestDrawn }, "The message just above the reply must already have its text. \(updates)")
        #expect(updates.allSatisfy { $0.ownRows <= 1 }, "\(updates)")
        #expect(recorder.rebuilt.isEmpty, "rows given a new view between two updates: \(recorder.rebuilt)")
    }

    /// A message that enters the conversation's outbox from anywhere but this window's own message box (a reply typed
    /// into a notification banner, a message a connected program sends) leaves the reader at the first unread: in every
    /// update the list applies from the send on, the New line stays at the top, the first unread message at its place, and
    /// the newest message off screen. Each is submitted through the account's outbox as its path submits it (the scene has
    /// no banner and no program to drive).
    @Test(arguments: [OutsideSend.bannerReply, .programMessage])
    func aMessageSentFromOutsideTheBoxLeavesTheReaderWhereTheyAre(_ origin: OutsideSend) async throws {
        let open = try await Self.launchWithThreePagesUnread()
        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { open.window.timeline.displayed.contains { $0.content == .readMarker } }
        _ = await open.scene.rest()
        let landed = open.window.timeline.topOffset(of: Self.first)
        let recorder = Recorder(open: open, room: Self.room)
        open.window.timeline.onApplied = { recorder.record() }
        let send = SendRoomEventCommand(
            room: Self.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(origin.body)),
            ]))

        _ = try await open.session.surface.sends.submit(send, origin: origin.commandOrigin)
        _ = await open.scene.rest()
        let after = open.window.timeline.topOffset(of: Self.first)
        let updates = recorder.updates
        await open.close()

        #expect(landed != nil)
        #expect(after == landed, "the first unread message moved from \(String(describing: landed)) to \(String(describing: after))")
        #expect(updates.allSatisfy { $0.lineAtTop && !$0.newestShown && $0.firstOffset == landed }, "\(updates)")
    }

    /// Where a message came from that this window's message box did not send.
    enum OutsideSend: Sendable, CustomStringConvertible {
        /// A reply typed into a notification banner.
        case bannerReply
        /// A message a connected program sent.
        case programMessage

        /// The message's text.
        var body: String {
            switch self {
            case .bannerReply: "on my way"
            case .programMessage: "summary of the day"
            }
        }

        /// The origin its command is recorded with.
        var commandOrigin: CommandOrigin {
            switch self {
            case .bannerReply: .ui
            case .programMessage: .agent
            }
        }

        /// Its name.
        var description: String {
            switch self {
            case .bannerReply: "banner reply"
            case .programMessage: "program's message"
            }
        }
    }

    /// Before Home's local page arrives, the old DM can still be on screen. Another trip through DMs
    /// must remember the destination of Home's pending read, even when several clicks share one frame.
    @Test func rapidRailSwitchesKeepThePendingHomeRoom() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 10) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(Self.room)
        open.session.chooseView(.directMessages)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()
        try await Self.commitUnread(in: open)

        open.session.chooseView(.home)
        open.session.chooseView(.directMessages)
        open.session.chooseView(.home)
        _ = await open.scene.rest()
        let restored = open.session.shownRoom
        let shown = open.window.timeline.model?.room
        let composer = open.window.pane.composer?.model.room
        await open.close()

        #expect(restored == Self.room)
        #expect(shown == Self.room)
        #expect(composer == Self.room)
    }

    @Test(arguments: [false, true])
    func aDetourThroughDMsKeepsTheHomeReadingPosition(hasDM: Bool) async throws {
        let read = SceneMessage.ownText("$read:fabric.test", in: Self.room, body: "all caught up", at: 1_700_000_190_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 50, extra: [read]) { scene, account in
            if hasDM {
                try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
            }
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(Self.room)
        let timeline = open.window.timeline
        let latest = TimelineRowID.item(.event(try EventId("$read:fabric.test")))
        await open.scene.settle { timeline.showsTop(of: latest) }
        #expect(timeline.scrollPage(.up))
        _ = await open.scene.rest()
        let anchor = try #require(timeline.readingPlace()?.anchors.first)

        open.window.perform(.directMessages)
        await open.scene.settle { open.session.shownRoom == (hasDM ? Self.other : nil) }
        _ = await open.scene.rest()

        #expect(open.session.shownRoom == (hasDM ? Self.other : nil))
        open.window.perform(.home)
        await open.scene.settle { open.session.shownRoom == Self.room && !timeline.displayed.isEmpty }
        _ = await open.scene.rest()
        let offset = timeline.topOffset(of: anchor.row)
        await open.close()

        #expect(abs((offset ?? .infinity) - anchor.offset) <= 1)
    }

    @Test(arguments: [false, true], [false, true])
    func aRoomDetourResumesTheScrolledRowUnlessThereIsNewUnread(incoming: Bool, usingScrollbar: Bool) async throws {
        let read = SceneMessage.ownText("$read:fabric.test", in: Self.room, body: "all caught up", at: 1_700_000_190_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 66, extra: [read])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(Self.room)
        let timeline = open.window.timeline
        let latest = TimelineRowID.item(.event(try EventId("$read:fabric.test")))
        await open.scene.settle { timeline.showsTop(of: latest) }
        if usingScrollbar {
            let clip = timeline.scrollView.contentView
            let y = (timeline.table.frame.height - clip.bounds.height) * 0.54
            clip.scroll(to: NSPoint(x: 0, y: y))
            timeline.scrollView.reflectScrolledClipView(clip)
        } else {
            #expect(timeline.scrollPage(.up))
        }
        _ = await open.scene.rest()
        let place = try #require(timeline.readingPlace())
        let anchor = try #require(place.anchors.first)
        #expect(!place.pinned)

        try await open.showRoomWithRows(Self.other)
        if incoming {
            try await Self.commitUnread(in: open)
            await open.scene.settle { Self.counted(open, Self.room) }
        }
        var offsets: [Double?] = []
        timeline.onApplied = {
            guard timeline.model?.room == Self.room, !timeline.displayed.isEmpty else { return }
            offsets.append(timeline.topOffset(of: incoming ? Self.first : anchor.row))
        }
        open.session.openFromConversationList(Self.room, origin: .pointer)
        await open.scene.settle { open.session.shownRoom == Self.room && !offsets.isEmpty }
        _ = await open.scene.rest()
        timeline.onApplied = {}
        let flash = timeline.searchJump
        let firstVisible = timeline.showsTop(of: Self.first)
        await open.close()

        #expect(!offsets.isEmpty)
        if incoming {
            #expect(firstVisible)
        } else {
            #expect(offsets.allSatisfy { abs(($0 ?? .infinity) - anchor.offset) <= 1 }, "\(offsets), expected \(anchor.offset)")
        }
        #expect(flash == nil)
    }

    /// A conversation with nothing unread opens at its newest message, as before (no New line).
    @Test func aConversationWithNothingUnreadOpensAtItsNewestMessage() async throws {
        let others = (0..<40).map { index in
            SceneMessage.text("$m\(index):fabric.test", in: Self.room, body: "message \(index)", at: 1_700_000_200_000 + Int64(index) * 1_000)
        }
        let read = SceneMessage.ownText("$mine:fabric.test", in: Self.room, body: "my answer", at: 1_700_000_300_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: others + [read])
        open.session.open(Self.other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.other }
        _ = await open.scene.rest()
        let mine = TimelineRowID.item(.event(try EventId("$mine:fabric.test")))

        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == Self.room && open.window.timeline.displayed.contains { $0.id == mine } }
        let newestShown = open.window.timeline.showsTop(of: mine)
        let line = open.window.timeline.displayed.contains { $0.content == .readMarker }
        await open.close()

        #expect(newestShown)
        #expect(!line)
    }

    /// The conversation opened.
    static let room = try! RoomId("!room0:fabric.test")
    /// The conversation shown before it.
    static let other = try! RoomId("!room1:fabric.test")
    /// The unread messages Alice wrote: more than three pages of 100.
    static let unread = 330
    /// The first of them.
    static let first = TimelineRowID.item(.event(try! EventId("$u0:fabric.test")))
    /// The newest of them.
    static let newest = TimelineRowID.item(.event(try! EventId("$u\(unread - 1):fabric.test")))

    /// The unread messages following the account's own read position.
    static let unreadMessages = (0..<unread).map { index in
        SceneMessage.text("$u\(index):fabric.test", in: room, body: "unread \(index)", at: 1_700_000_200_000 + Int64(index) * 1_000)
    }

    /// Commits the events on the runtime's writer while the test holds the next UI frame.
    static func commitUnread(in open: OpenWindow, messages: [SceneMessage] = unreadMessages) async throws {
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let room = try #require(messages.first?.room)
        try #require(messages.allSatisfy { $0.room == room })
        let edges = SyncTimelineEdges(
            limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(1_000), since: try SyncToken("s0"), epoch: 1)
        let events = try messages.map { try $0.batchEvent() }
        let batch = try ServerOrderedBatch(room: room, events: events, arrival: .liveSync, edges: .sync(edges))
        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "seeded room has no live end"))
                }
            }
        }
    }

    /// A window showing the other conversation, with `room` read up to the account's own message and 330 messages from
    /// Alice after it, which the list counts unread.
    static func launchWithThreePagesUnread() async throws -> OpenWindow {
        let read = SceneMessage.ownText("$read:fabric.test", in: room, body: "where I stopped", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 3, extra: [read] + unreadMessages)
        open.session.open(other, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == other }
        _ = await open.scene.rest()
        if await open.scene.settleEnding(until: { counted(open, room) }) != .held {
            let badges = open.session.list.displayed.map { "\($0.id.rawValue): \(String(describing: $0.badge))" }
            Issue.record("the list does not count the conversation unread: \(badges)")
        }
        return open
    }

    /// What one update of the transcript showed.
    struct Update: CustomStringConvertible {
        /// Whether the New line's top was where it rests: under the bar over the transcript while the bar shows.
        let lineAtTop: Bool
        /// How far the first unread message's top lay below the viewport's top, while on screen.
        let firstOffset: Double?
        /// Whether the newest unread message's top was on screen.
        let newestShown: Bool
        /// Whether the newest incoming message actually had lines to draw in this update.
        let newestDrawn: Bool
        /// How many rows of the account's own messages and sends the list held, apart from the one it was read up to.
        let ownRows: Int
        /// Whether the own row was the list's last message row.
        let ownIsLast: Bool
        /// Whether the own row's top was on screen.
        let ownShown: Bool

        /// One line.
        var description: String {
            "line at top \(lineAtTop), first at \(firstOffset.map { String($0) } ?? "off screen"), newest shown \(newestShown), "
                + "drawn \(newestDrawn), own rows \(ownRows) (last \(ownIsLast), shown \(ownShown))"
        }
    }

    /// Records every update the transcript applies while it shows the conversation, and the rows given a new view
    /// between two updates.
    @MainActor
    final class Recorder {
        let open: OpenWindow
        /// The conversation.
        let room: RoomId
        /// Every update, in order.
        private(set) var updates: [Update] = []
        /// The rows whose view changed between two updates that both had one for them.
        private(set) var rebuilt: [TimelineRowID] = []
        /// The view of each row at the last update.
        private var views: [TimelineRowID: ObjectIdentifier] = [:]

        /// A recorder of nothing yet.
        init(open: OpenWindow, room: RoomId) {
            self.open = open
            self.room = room
        }

        /// Records the update the transcript just applied.
        func record() {
            let timeline = open.window.timeline
            guard open.session.shownRoom == room, !timeline.displayed.isEmpty else {
                return
            }
            let own = timeline.displayed.filter { item in
                if case .outgoing = item.content {
                    return true
                }
                guard let header = TimelineRowHeader.header(of: item.content) else {
                    return false
                }
                return header.sender == AppScene.me && item.id != .item(.event(try! EventId("$read:fabric.test")))
            }
            let lastMessage = timeline.displayed.last { item in
                if case .outgoing = item.content {
                    return true
                }
                return TimelineRowHeader.header(of: item.content) != nil
            }
            let line = timeline.displayed.first { $0.content == .readMarker }?.id
            let loaded = timeline.loadedRowViews()
            let newest = timeline.displayed.firstIndex { $0.id == OpensAtFirstUnreadTests.newest }.flatMap { loaded[$0] }
            updates.append(
                Update(
                    lineAtTop: line.flatMap { timeline.topOffset(of: $0) }.map { abs($0 - Double(timeline.newLineRest)) < 1 } ?? false,
                    firstOffset: timeline.showsTop(of: OpensAtFirstUnreadTests.first) ? timeline.topOffset(of: OpensAtFirstUnreadTests.first) : nil,
                    newestShown: timeline.showsTop(of: OpensAtFirstUnreadTests.newest),
                    newestDrawn: newest.map { !$0.textView.isHidden && !$0.textView.lineFrames.isEmpty } ?? false, ownRows: own.count,
                    ownIsLast: own.first.map { $0.id == lastMessage?.id } ?? false, ownShown: own.first.map { timeline.showsTop(of: $0.id) } ?? false))
            var now: [TimelineRowID: ObjectIdentifier] = [:]
            for (index, view) in loaded {
                guard timeline.displayed.indices.contains(index) else {
                    continue
                }
                let id = timeline.displayed[index].id
                now[id] = ObjectIdentifier(view)
                if let before = views[id], before != ObjectIdentifier(view) {
                    rebuilt.append(id)
                }
            }
            views = now
        }
    }

    /// Whether the list counts `room` unread.
    static func counted(_ open: OpenWindow, _ room: RoomId) -> Bool {
        switch open.session.list.displayed.first(where: { $0.id == room })?.badge {
        case .highlight?, .notify?, .quiet?: true
        default: false
        }
    }
}
