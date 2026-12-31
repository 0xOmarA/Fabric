import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// Search previews keep the results usable until the local conversation is ready. Only the latest choice can open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPreviewNavigationTests {
    /// Opens a 1440 pt window over two rooms and searches "message", which matches messages in both.
    private static func searching() async throws -> (open: OpenWindow, search: WindowSearch) {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 4 }
        return (open, search)
    }

    /// A matching commit should reach a settled search without a debounce, keeping the chosen message.
    @Test func anIncomingHitAppearsWithoutWaitingForTypingOrMovingThePreview() async throws {
        let (open, search) = try await Self.searching()
        await open.waitUntilOwned()
        let chosen = try #require(search.page.cards.first?.result.record.event)
        await open.scene.settled { search.page.choose(chosen) }
        await open.scene.settle { open.window.timeline.searchJump?.event == chosen }

        let started = open.scene.time.continuous.now.offset
        let message = SceneMessage.text("$matching:fabric.test", in: open.rooms[0], body: "A matching message", at: 1_700_000_200_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [message])
        await open.scene.settle { search.page.cards.count == 5 }
        let elapsed = open.scene.time.continuous.now.offset - started
        let selected = search.page.cards.filter(\.chosen).map(\.result.record.event)
        let selectedEvent = open.window.timeline.searchJump?.event
        await open.close()

        #expect(elapsed < .milliseconds(100))
        #expect(selected == [chosen])
        #expect(selectedEvent == chosen)
    }

    /// The search result itself is unchanged when somebody replies to it.
    @Test func aVisibleResultGainsItsReplyWithoutReplacingTheCard() async throws {
        let room = OpensAtFirstUnreadTests.room
        let root = SceneMessage.text("$proof:fabric.test", in: room, body: "proofing", at: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [root])
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "proofing") }
        await open.scene.settle { search.page.cards.count == 1 }
        let card = try #require(search.page.cards.first)
        let reply = SceneMessage(
            room: room, id: "$answer:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"Ready","m.relates_to":{"rel_type":"m.thread","event_id":"$proof:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$proof:fabric.test"}}}"#,
            timestamp: 1_700_000_300_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [reply])
        await open.scene.settle { card.spoken.contains("1 reply") }
        let kept = search.page.cards.first === card
        await open.close()
        #expect(kept)
    }

    /// Two Down presses in the same turn as Return reach the new query's second
    /// card even if a different page is parked for history.
    @Test(arguments: [false, true])
    func aFreshSearchNeverReattachesTheOldHitsOrStepsIntoThem(commit: Bool) async throws {
        let (open, search) = try await Self.searching()
        let field = open.window.searchField
        field.onEscape()
        #expect(!search.isOpen)

        search.search(for: "message 1")
        let previous = search.page.cards.count
        let moved = field.driver.command(#selector(NSResponder.moveDown(_:)))
        search.page.step(1)
        if commit { search.page.commitChosen() }
        let premature = search.page.chosen
        await search.page.model.settled()
        await search.page.settled()
        if commit { await open.scene.settle { !search.isOpen } }
        let opened = !search.isOpen
        let cards = search.page.cards
        let destination = open.session.shownRoom
        let selected = cards.filter(\.chosen).map(\.result.record.event)
        await open.close()

        #expect(previous == 0)
        #expect(moved && premature == nil)
        #expect(opened == commit)
        #expect(cards.count == 2)
        if commit { #expect(destination == cards.dropFirst().first?.result.record.room) }
        #expect(selected == Array(cards.dropFirst().prefix(1)).map(\.result.record.event))
    }

    @Test func leavingBeforeAnAnswerArrivesCancelsTheQueuedPreview() async throws {
        let (open, search) = try await Self.searching()
        let field = open.window.searchField

        search.search(for: "message 1")
        let moved = field.driver.command(#selector(NSResponder.moveDown(_:)))
        field.onEscape()
        await search.page.model.settled()
        await search.page.settled()
        let selected = search.page.cards.contains(where: \.chosen)
        let closed = !search.isOpen
        await open.close()

        #expect(moved && closed)
        #expect(!selected)
    }

    @Test(arguments: [false, true])
    func findBeforeTheFirstAnswerStartsAtTheCorrectEnd(previous: Bool) async throws {
        let (open, search) = try await Self.searching()
        let window = try #require(open.window.window)
        let field = open.window.searchField
        field.onEscape()
        window.makeFirstResponder(field.field)
        let key = try #require(ConversationMenuTests.key("g", previous ? [.command, .shift] : [.command], in: window))
        search.search(for: "message 1")
        #expect(window.performKeyEquivalent(with: key))
        await search.page.model.settled()
        await search.page.settled()
        let matches = search.page.cards
        #expect(matches.count == 2)
        #expect(search.page.chosen == (previous ? matches.last : matches.first)?.result.record.event)
        await open.close()
    }

    /// In the room search started from, type-anywhere used to send the next query as a message.
    /// In a different room the very same keys disappeared.
    @Test(arguments: [0, 1])
    func typingFromAResultReplacesTheQueryAndNeverWritesToItsRoom(index: Int) async throws {
        let (open, search) = try await Self.searching()
        let window = try #require(open.window.window)
        let room = open.rooms[index]
        let card = try #require(search.page.cards.first { $0.result.record.room == room })
        window.makeFirstResponder(search.page.document)
        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle {
            search.presenter.chosen && open.window.timeline.searchJump?.event == card.result.record.event && open.window.pane.composer?.draftRestored == true
        }
        let composer = try #require(open.window.pane.composer?.textView)
        #expect(window.firstResponder === search.page.document)
        if index == 1 {
            window.makeFirstResponder(composer)
            let next = try #require(ConversationMenuTests.key("g", [.command], in: window))
            #expect(window.performKeyEquivalent(with: next))
            let another = try #require(search.page.cards.first { $0.result.record.room != room })
            search.page.choose(another.result.record.event)
            window.firstResponder?.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
        }
        for letter in "train" {
            window.sendEvent(try ComposerFocusRealWindowTests.key(String(letter), window))
        }
        await open.commandsSettled()
        window.sendEvent(try ComposerFocusRealWindowTests.key("s", window))
        let field = open.window.searchField
        #expect(field.field.stringValue == "trains")
        #expect(field.field.currentEditor() === window.firstResponder)
        #expect(composer.string.isEmpty)
        #expect(open.window.pane.composer?.textView.string.isEmpty == true)
        await open.close()
    }

    @Test func aDistantMatchAndItsNeighboursAreReadableOnTheFirstScroll() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 60)
        SearchWindowTests.resize(try #require(open.window.window), to: NSSize(width: 1320, height: 840))
        try await open.showRoomWithRows(open.rooms[0])
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "message 12") }
        await open.scene.settle { search.page.cards.count == 1 }
        let event = try #require(search.page.cards.first?.result.record.event)
        let timeline = open.window.timeline
        let model = try #require(timeline.model)
        let target = try #require(timeline.jumpRow(of: event))
        let clip = timeline.scrollView.contentView
        try #require(!clip.bounds.intersects(timeline.table.rect(ofRow: target)))
        var readable: Bool?
        let observation = NotificationObservation(center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost) {
            guard readable == nil, let width = timeline.layoutWidth, clip.bounds.intersects(timeline.table.rect(ofRow: target)) else { return }
            let rows = timeline.table.rows(in: clip.bounds)
            let items = Array(timeline.displayed[rows.lowerBound..<rows.upperBound])
            readable = open.window.textLayout.unprepared(items, in: model.key, width: width).isEmpty
        }
        await open.scene.settled { search.page.choose(event) }
        await open.scene.settle { timeline.searchJump?.event == event }
        observation.cancel()
        #expect(readable == true)
        #expect(timeline.model === model)
        await open.close()
    }

    /// An adjacent hit in an existing preview moves the highlight without another read receipt.
    @Test func nearbyPreviewFollowsTheHighlightWithoutReplacingTheTranscriptOrDraft() async throws {
        let (open, search) = try await Self.searching()
        let hits = search.page.cards.filter { $0.result.record.room == open.rooms[1] }
        let first = try #require(hits.first?.result.record.event)
        let next = try #require(hits.last?.result.record.event)
        try #require(first != next)
        await open.scene.settled { search.page.choose(first) }
        await open.scene.settle {
            search.presenter.chosen && open.window.timeline.searchJump?.event == first && open.window.pane.composer?.draftRestored == true
        }
        let model = try #require(open.window.timeline.model)
        let composer = try #require(open.window.pane.composer)
        let reads = FilesTabCompositionTests.receipts(in: open)

        await open.scene.settled { search.page.choose(next) }
        let expected = LaunchMilestone.eventShown(room: open.rooms[1], event: next)
        await open.scene.settle { open.window.timeline.searchJump?.event == next && open.scene.milestones.milestones.contains(expected) }
        let samePage = open.window.timeline.model === model
        let sameComposer = open.window.pane.composer === composer
        let reported = open.scene.milestones.milestones.contains(expected)
        let selected = hits.filter(\.chosen).map(\.result.record.event)
        let after = FilesTabCompositionTests.receipts(in: open)
        await open.close()

        #expect(samePage)
        #expect(sameComposer)
        #expect(reported)
        #expect(selected == [next])
        #expect(after == reads)
    }

    @Test func searchingAndRefiningKeepTheReadingColumnAndOnlyExplicitlyPreviewMatches() async throws {
        let (open, search) = try await Self.searching()
        let width = search.presenter.appliedWidth
        #expect(search.presenter.arrangement == .beside && !search.presenter.chosen)
        #expect(open.session.shownRoom == open.rooms[0])
        let other = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        let reads = FilesTabCompositionTests.receipts(in: open)
        await open.scene.settled { search.page.choose(other.result.record.event) }
        await open.scene.settle { search.presenter.chosen && open.session.shownRoom == open.rooms[1] }
        let transcript = try #require(open.window.timeline.model)
        #expect(search.presenter.appliedWidth == width)
        search.search(for: "message 1")
        #expect(search.presenter.arrangement == .beside && search.presenter.appliedWidth == width)
        await open.scene.settle { search.page.cards.count == 2 }
        #expect(search.presenter.arrangement == .beside && !search.presenter.chosen)
        #expect(open.window.timeline.searchJump == nil)
        #expect(open.window.timeline.model === transcript)
        #expect(FilesTabCompositionTests.receipts(in: open) == reads)
        await open.scene.settled { open.window.searchField.escape() }
        #expect(open.session.shownRoom == open.rooms[0] && !open.window.publisher.showsSearchPreview)
        await open.close()
    }

    /// The preview opens beside the results with the selected message on screen.
    @Test func aChosenResultOpensWithItsMessage() async throws {
        let (open, search) = try await Self.searching()
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })

        let held = try #require(await HeldReaders.hold(open.session.surface.readers, in: open.scene))
        search.page.choose(card.result.record.event)
        let waiting = (open.session.shownRoom, card.chosen, card.opening)
        await held.release()
        await open.scene.settle { search.presenter.chosen }
        let opening = (open.session.shownRoom, open.window.timeline.displayed.contains { $0.shownEvent == card.result.record.event }, card.opening)
        await open.scene.settle { open.window.pane.composer?.draftRestored == true }
        let shown = (open.window.paneCurtainShows, search.presenter.arrangement, open.window.timeline.displayed.isEmpty, open.window.pane.composer?.draftRestored)
        await open.close()

        #expect(waiting.0 == open.rooms[0] && waiting.1 && waiting.2)
        #expect(opening.0 == open.rooms[1])
        #expect(opening.1 && !opening.2)
        #expect(!shown.0)
        #expect(shown.1 == .beside)
        #expect(!shown.2)
        #expect(shown.3 == true)
    }

    /// Two rapid choices leave only the second timeline's rows in the pane.
    @Test func anotherChoiceSupersedesAnOpeningResult() async throws {
        let (open, search) = try await Self.searching()
        let first = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        let second = try #require(search.page.cards.first { $0.result.record.room == open.rooms[0] })

        await open.scene.settled {
            search.page.choose(first.result.record.event)
            search.page.choose(second.result.record.event)
        }
        await open.scene.settle { search.presenter.chosen && open.window.timeline.displayed.contains { $0.shownEvent == second.result.record.event } }
        let shown = (open.session.shownRoom, open.window.timeline.model?.room, open.window.paneCurtainShows)
        await open.close()

        #expect(shown.0 == open.rooms[0])
        #expect(shown.1 == open.rooms[0])
        #expect(!shown.2)
    }

    /// Escape during an open closes the preview and restores the starting conversation.
    @Test func escapeDropsAnOpeningResult() async throws {
        let (open, search) = try await Self.searching()
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })

        await open.scene.settled {
            search.page.choose(card.result.record.event)
            search.page.document.cancelOperation(nil)
        }
        let dropped = (search.isOpen, open.window.paneCurtainShows)
        _ = await open.scene.rest()
        let after = (search.isOpen, search.presenter.chosen, open.session.shownRoom)
        await open.close()

        #expect(!dropped.0)
        #expect(!dropped.1)
        #expect(!after.0)
        #expect(!after.1)
        #expect(after.2 == open.rooms[0])
    }

    /// Replacing a preview opens on the new message.
    @Test func replacingAPreviewShowsTheNewDestination() async throws {
        let (open, search) = try await Self.searching()
        let first = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        let second = try #require(search.page.cards.first { $0.result.record.room == open.rooms[0] })
        await open.scene.settled { search.page.choose(first.result.record.event) }
        await open.scene.settle { search.presenter.chosen && !open.window.paneCurtainShows }

        await open.scene.settled { search.page.choose(second.result.record.event) }
        await open.scene.settle { open.window.timeline.displayed.contains { $0.shownEvent == second.result.record.event } }
        let pictured = (open.window.paneCurtainShows, search.presenter.arrangement, open.session.shownRoom)
        await open.scene.settle { open.window.pane.composer?.draftRestored == true }
        let lifted = (open.window.timeline.model?.room, open.window.timeline.displayed.isEmpty, open.window.pane.composer?.draftRestored)
        await open.close()

        #expect(!pictured.0)
        #expect(pictured.1 == .beside)
        #expect(pictured.2 == open.rooms[0])
        #expect(lifted.0 == open.rooms[0])
        #expect(!lifted.1)
        #expect(lifted.2 == true)
    }
}
