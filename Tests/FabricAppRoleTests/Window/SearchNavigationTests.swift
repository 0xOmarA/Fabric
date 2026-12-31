import AppKit
import FabricComponents
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricTestViews
import FabricUI
import Testing

/// Search's results as a place in the main window (DESIGN.md 3.6.3 to 3.6.6) through the production composition: Back
/// and Forward around the results, a space result choosing its rail tile, the opened event's flash beside the results,
/// and focus after the query is refined.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchNavigationTests {
    @Test(arguments: [false, true])
    func aRoomResultLeavesDMsOnlyWhenOpened(previewFirst: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: DetailsActionsCompositionTests.namedDirectChat())
        }
        let direct = DetailsActionsCompositionTests.direct
        let controller = open.window
        SearchWindowTests.resize(try #require(controller.window), to: NSSize(width: 1320, height: 840))
        await open.scene.settled { controller.perform(.directMessages) }
        await open.scene.settle { open.session.shownRoom == direct }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 1 }
        let result = try #require(search.page.cards.first?.result)
        search.page.choose(result.record.event)
        if previewFirst { await open.scene.settle { open.session.shownRoom == result.record.room } }
        #expect(open.session.listView.tab == .directMessages && open.session.list.selectedRoom == direct)
        await open.scene.settled { search.page.commitChosen() }
        await open.scene.settle { !search.isOpen && open.session.shownRoom == result.record.room }
        #expect(open.session.listView.tab == .home && open.session.list.selectedRoom == result.record.room)
        await open.scene.settled { controller.perform(.back) }
        #expect(search.isOpen)
        await open.scene.settled { controller.perform(.back) }
        await open.scene.settle { open.session.shownRoom == direct }
        #expect(open.session.listView.tab == .directMessages && open.session.list.selectedRoom == direct)
        await open.close()
    }

    /// The person moves quickly down the list: the first conversation's draft restore is slow (held here), the second
    /// conversation opens and is kept, then the first's write lands. The next launch opens on the second, the one the
    /// person stopped on; without the order kept, the first's late write left the earlier conversation. The window
    /// starts with no conversation.
    @Test func anEarlierOpenWhoseDraftWasSlowerDoesNotKeepItsConversation() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.commandsSettled()
        open.session.showNoRoom()
        let state = try #require(open.composition.process).uiState.database
        let stored: () async -> StoredSelection? = { try? await SelectionStore(database: state).selection() }
        let account = open.account.key
        let held = HeldFirstPass()
        open.session.selectionKeeping = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { held.gate.waiting == 1 }
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle(untilAsync: { await stored() == .room(account, open.rooms[1]) })

        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let kept = await stored()
        let shown = open.session.shownRoom
        await open.close()

        #expect(shown == open.rooms[1])
        #expect(kept == .room(account, open.rooms[1]), "the next launch would open on \(String(describing: kept))")
    }

    /// Return on a result makes its conversation the window's (its list row selected, search closed); Back shows the
    /// results again with their query, tab and chosen result; Back again leaves them for the conversation search started
    /// from, as the history's Back (no new visit of it); Forward shows them again and Forward again the result, as a
    /// browser walks the same steps. A chosen result beside the results is no visit of Back's history and no choice of
    /// the list pane, whose row stays the conversation search started from, nor the selection kept for the next launch;
    /// Return's conversation is all three.
    @Test func returnOnAResultOpensItAndBackReturnsToResults() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 6 }
        search.page.model.choose(.messages)
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })
        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let previewed = controller.history.entries.map(\.room)
        let previewRow = open.session.list.room(atRow: open.session.list.table.selectedRow)
        let state = try #require(open.composition.process).uiState.database
        let stored: () async -> StoredSelection? = { try? await SelectionStore(database: state).selection() }
        let account = open.account.key
        await open.scene.settle(untilAsync: { await stored() == open.session.keptSelection.map { .room(account, $0) } })
        let keptAtPreview = await stored()

        await open.scene.settled { search.page.commitChosen() }
        await open.scene.settle(untilAsync: { await stored() == open.session.keptSelection.map { .room(account, $0) } })
        let keptAtReturn = await stored()
        let committed = (search.isOpen, open.session.shownRoom, controller.history.entries.map(\.room))
        let listRow = open.session.list.table.selectedRow
        let roomRow = open.session.list.row(of: open.rooms[1])
        let selectedListRoom = open.session.list.room(atRow: listRow)
        await open.scene.settled { controller.perform(.back) }
        let back = (
            search.isOpen, controller.searchField.field.stringValue, search.page.model.text.text, search.page.model.kind, search.page.chosen,
            open.session.shownRoom
        )
        await open.scene.settled { controller.perform(.back) }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let left = (
            search.isOpen, controller.searchField.field.stringValue, controller.toolbar.navigation.forward, controller.history.entries.map(\.room),
            controller.history.current?.room
        )
        await open.scene.settled { controller.perform(.forward) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let forward = (search.isOpen, search.page.model.text.text, search.page.model.kind, search.page.chosen, controller.toolbar.navigation.forward)
        await open.scene.settled { controller.perform(.forward) }
        let forwardAgain = (search.isOpen, open.session.shownRoom, controller.history.entries.map(\.room), controller.history.current?.room)
        await open.close()

        #expect(previewed == [open.rooms[0]])
        #expect(previewRow == open.rooms[0])
        #expect(keptAtPreview == .room(account, open.rooms[0]))
        #expect(keptAtReturn == .room(account, open.rooms[1]))
        #expect(committed.0 == false)
        #expect(committed.1 == open.rooms[1])
        #expect(committed.2 == [open.rooms[0], open.rooms[1]])
        #expect(roomRow != nil && listRow == roomRow)
        #expect(selectedListRoom == open.rooms[1])
        #expect(back.0)
        #expect(back.1 == "message")
        #expect(back.2 == "message")
        #expect(back.3 == .messages)
        #expect(back.4 == card.result.record.event)
        #expect(back.5 == open.rooms[1])
        #expect(left.0 == false)
        #expect(left.1 == "")
        #expect(left.2 == .enabled)
        #expect(left.3 == [open.rooms[0], open.rooms[1]])
        #expect(left.4 == open.rooms[0])
        #expect(forward.0)
        #expect(forward.1 == "message")
        #expect(forward.2 == .messages)
        #expect(forward.3 == card.result.record.event)
        #expect(forward.4 == .enabled)
        #expect(forwardAgain.0 == false)
        #expect(forwardAgain.1 == open.rooms[1])
        #expect(forwardAgain.2 == [open.rooms[0], open.rooms[1]])
        #expect(forwardAgain.3 == open.rooms[1])
    }

    @Test(arguments: [false, true])
    func escapeFromAnotherRoomsPreviewPreservesTheChoiceToStartFresh(startFresh: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        try await open.showRoomWithRows(open.rooms[0])
        let writer = try #require(controller.pane.composer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("Staff are meeting by the ", replacementRange: writer.textView.selectedRange())
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(open.rooms[0])
        let before = try #require(controller.pane.composer)
        await open.scene.settle { before.draftRestored }
        if startFresh { before.prepareForReply() }
        try #require(before.textView.string == (startFresh ? "" : "Staff are meeting by the "))
        try #require(window.makeFirstResponder(before.textView))
        let field = controller.searchField
        try #require(window.makeFirstResponder(field.field))
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.driver.confirm() }
        let search = try #require(controller.search)
        await open.scene.settle { search.page.cards.count == 4 }
        let other = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        await open.scene.settled { search.page.choose(other.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && search.presenter.chosen }
        try #require(open.session.shownRoom == open.rooms[1])
        field.escape()
        window.sendEvent(try ComposerFocusRealWindowTests.key("a", window, code: 0))
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(controller.pane.composer?.textView.string == (startFresh ? "a" : "Staff are meeting by the a"))
        if startFresh { #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("Staff are meeting")) }
        await open.close()
    }

    /// B-70: Escape on the results page closes them and shows the conversation search started from, and keeps them:
    /// Forward shows them again as they were, the query, the kind and the chosen result. Fails if Escape throws the search
    /// away (develop df0911286f: Forward was disabled after Escape and the query, cards and filters were gone).
    @Test func escapeClosesTheResultsAndForwardShowsThemAgain() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let original = controller.timeline.displayed.map(\.id)
        try #require(!original.isEmpty)
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 6 }
        search.page.model.choose(.messages)
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })
        await open.scene.settled { search.page.choose(card.result.record.event) }

        await open.scene.settle { open.session.shownRoom == open.rooms[1] && !controller.timeline.displayed.isEmpty }
        try #require(open.session.shownRoom == open.rooms[1])
        controller.searchField.escape()
        window.layoutIfNeeded()
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(controller.timeline.displayed.map(\.id) == original)
        await open.commandsSettled()
        let escaped = (search.isOpen, controller.toolbar.navigation.forward)
        await open.scene.settled { controller.perform(.forward) }
        let forward = (search.isOpen, search.page.model.text.text, search.page.model.kind, search.page.chosen)
        await open.close()

        #expect(escaped.0 == false)
        #expect(escaped.1 == .enabled)
        #expect(forward.0)
        #expect(forward.1 == "message")
        #expect(forward.2 == .messages)
        #expect(forward.3 == card.result.record.event)
    }

    /// While the results are open, Forward never walks the room history behind them: with a conversation ahead in the
    /// history, the toolbar's Forward is disabled and the command changes nothing beside the results, and Escape then
    /// shows the conversation search started from.
    @Test func forwardWhileResultsAreOpenNeverWalksTheHistoryBehindThem() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        await open.scene.settled { open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main) }
        await open.scene.settled { controller.perform(.back) }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 4 }

        let offered = (controller.canPerform(.forward), controller.toolbar.navigation.forward)
        await open.scene.settled { controller.perform(.forward) }
        let afterForward = (search.isOpen, open.session.shownRoom, controller.history.current?.room)
        await open.scene.settled { search.page.document.cancelOperation(nil) }
        let afterEscape = open.session.shownRoom
        await open.close()

        #expect(offered.0 == false)
        #expect(offered.1 == .disabled)
        #expect(afterForward.0)
        #expect(afterForward.1 == open.rooms[0])
        #expect(afterForward.2 == open.rooms[0])
        #expect(afterEscape == open.rooms[0])
    }

    /// Below 980 pt a chosen result replaces the results and Back returns to them, so the toolbar's Back is enabled
    /// while the room history has nothing behind it (the result is in the only conversation the window showed), and
    /// stays enabled once the results show again (Back then leaves them).
    @Test func toolbarBackIsEnabledWhileItReturnsToTheResultsBelowNineHundredEighty() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 960, height: 800))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 2 }
        let card = try #require(search.page.cards.first)

        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle { search.presenter.chosen }
        let replaced = (search.presenter.arrangement, controller.history.canStep(.back), controller.toolbar.navigation.back)
        await open.scene.settled { controller.perform(.back) }
        let returned = (search.presenter.arrangement, controller.toolbar.navigation.back)
        await open.close()

        #expect(replaced.0 == .conversationOnly)
        #expect(replaced.1 == false)
        #expect(replaced.2 == .enabled)
        #expect(returned.0 == .resultsOnly)
        #expect(returned.1 == .enabled)
    }

    /// A message result opens its conversation beside the results on a window centred on the event; once its row
    /// shows it flashes `jumpFlashTint` with its bar for 1 s on the window's clock (still flashing a millisecond
    /// before), and then the row shows nothing of it: no tint and no bar, its pixels those of the same row never flashed
    /// (the owner's report of 2026-11-17: a highlight that never stops). The matched words stay marked throughout, and
    /// so once the window's appearance restyles the timeline; choosing another result (in the other conversation) moves
    /// the jump to it.
    @Test func openingAResultFlashesTheEventBesideTheResults() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let target = try EventId("$m1-20:fabric.test")
        let other = try EventId("$m0-20:fabric.test")
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message 20") }
        await open.scene.settle { search.page.cards.map(\.result.record.event).sorted { $0.rawValue < $1.rawValue } == [other, target] }

        await open.scene.settled { search.page.choose(target) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && Self.rowView(of: target, in: controller.timeline)?.textView.text != nil }
        let view = try #require(Self.rowView(of: target, in: controller.timeline))
        let middle = SearchWindowTests.middleRow(of: controller)
        let flash = try #require(controller.timeline.searchJump?.flash)
        let now = TimeSourceInstantClock(time.timeSource).now()
        let flashing = (
            controller.timeline.searchJump?.phase, view.jumpFlash, view.textView.matches, view.textView.matchedRanges.count, view.jumpTintColour?.alpha ?? 0,
            view.showsJumpBar
        )
        await time.advance(by: now.duration(to: flash.upperBound) - .milliseconds(1))
        let almost = (controller.timeline.searchJump?.phase, view.jumpFlash)
        await time.advance(by: .milliseconds(1))
        await open.scene.settle { controller.timeline.searchJump?.phase == .ended }
        let rested = (view.jumpFlash, view.textView.matches, view.jumpTintColour, view.showsJumpBar)
        let endedPixels = try Self.pixels(of: view)
        view.showJump(.waiting, marks: ["message", "20"], options: DisplayOptions())
        let unflashedPixels = try Self.pixels(of: view)
        view.showJump(.ended, marks: ["message", "20"], options: DisplayOptions())
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
        await open.scene.settle { Self.rowView(of: target, in: controller.timeline)?.textView.text != nil }
        let restyled = Self.rowView(of: target, in: controller.timeline).map { ($0.jumpFlash, $0.textView.matchedRanges.count) }
        await open.scene.settled { search.page.choose(other) }
        await open.scene.settle { controller.timeline.displayed.contains { $0.id == .item(.event(other)) } }
        let moved = controller.timeline.searchJump?.event
        await open.close()

        #expect(middle == .item(.event(target)))
        #expect(flash.lowerBound.duration(to: flash.upperBound) == .seconds(1))
        #expect(flashing.0 == .flashing)
        #expect(flashing.1 == .flashing)
        #expect(flashing.2 == ["message", "20"])
        #expect(flashing.3 == 2, "\(flashing.3) marked ranges")
        #expect(flashing.4 > 0)
        #expect(flashing.5)
        #expect(almost.0 == .flashing)
        #expect(almost.1 == .flashing)
        #expect(rested.0 == .ended)
        #expect(rested.1 == ["message", "20"])
        #expect(rested.2 == nil)
        #expect(!rested.3)
        #expect(endedPixels == unflashedPixels, "the row after its flash draws as a row never flashed")
        #expect(restyled?.0 == .ended)
        #expect(restyled?.1 == 2)
        #expect(moved == other)
    }

    /// The pixels `view`'s layers draw, as bytes of a bitmap of its size.
    static func pixels(of view: NSView) throws -> Data {
        view.layoutSubtreeIfNeeded()
        let rep = try ComponentGallery.blankBitmap(size: view.bounds.size)
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        try #require(view.layer).render(in: context.cgContext)
        context.flushGraphics()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// The row view the timeline shows for `event`, if the table made one.
    static func rowView(of event: EventId, in timeline: TimelineViewController) -> TimelineRowView? {
        guard let index = timeline.displayed.firstIndex(where: { $0.id == .item(.event(event)) }) else {
            return nil
        }
        return timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
    }

    /// A result chosen beside search is transient. Only committing it leaves the thread.
    @Test(arguments: [false, true])
    func previewFromAReplyKeepsTheThreadForEscapeOnly(commit: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch(messagesPerRoom: 1)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let reply = try #require(controller.threadCard.composer)
        await open.scene.settle { reply.draftRestored }
        try #require(window.makeFirstResponder(reply.textView))
        reply.textView.insertText("one", replacementRange: NSRange(location: NSNotFound, length: 0))
        let field = controller.searchField
        try #require(window.makeFirstResponder(field.field))
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.driver.confirm() }
        let search = try #require(controller.search)
        await open.scene.settle { search.page.cards.count == 2 }
        let other = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })

        await open.scene.settled { search.page.choose(other.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && search.presenter.chosen }
        let keyboard = field.focused || window.firstResponder === search.page.document
        let concealed = !controller.split.isRightCardShown
        if commit {
            await open.scene.settled { search.page.commitChosen() }
        } else {
            field.escape()
            (window.firstResponder as? NSTextView)?.insertText(" more", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let returned = window.firstResponder === reply.textView && controller.threadCard.composer === reply
        let expectedCard = commit ? ThreadCardCompositionTests.cardIsGone(open) : ThreadCardCompositionTests.cardIsOpen(open)
        let draft = reply.textView.string
        let channel = controller.pane.composer?.textView.string
        let room = open.session.shownRoom
        await open.close()

        #expect(concealed && keyboard)
        #expect(expectedCard)
        #expect(room == open.rooms[commit ? 1 : 0])
        #expect(channel == "")
        if !commit {
            #expect(returned)
            #expect(draft == "one more")
        }
    }

    enum NextChoice: CaseIterable { case type, typeAfterOpening, commit }

    /// A reply opened inside a result belongs to that preview. Choosing another
    /// result must retire it before the next key, even while the next room loads.
    @Test(arguments: [false, true], NextChoice.allCases)
    func leavingAThreadInSearchNeverTypesIntoThePreviousResult(sameRoom: Bool, choice: NextChoice) async throws {
        let open = try await ThreadCardCompositionTests.launch(rootBody: "message about the entrance", messagesPerRoom: 1)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        let first = open.rooms[0]
        let next = open.rooms[sameRoom ? 0 : 1]
        let root = ThreadCardCompositionTests.root
        try await open.showRoomWithRows(first)
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 3 }
        let other = try #require(search.page.cards.first { $0.result.record.room == next && $0.result.record.event != root })
        await open.scene.settled { search.page.choose(root) }
        let timeline = TimelineKey(account: open.account.key, room: first, thread: .main)
        await open.scene.settled { controller.openThread(root, in: timeline) }
        await open.scene.settle { controller.threadCard.composer?.draftRestored == true }
        let reply = try #require(controller.threadCard.composer)
        try #require(window.makeFirstResponder(reply.textView))
        reply.textView.insertText("Keep this reply", replacementRange: reply.textView.selectedRange())

        search.page.choose(other.result.record.event)
        if choice == .typeAfterOpening { await open.commandsSettled() }
        let resultsHaveFocus = window.firstResponder === search.page.document
        if choice == .commit { window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36)) }
        window.sendEvent(try ComposerFocusRealWindowTests.key("s", window, code: 1))
        await open.commandsSettled()
        #expect(resultsHaveFocus)
        #expect(!controller.split.isRightCardShown)
        if choice == .commit {
            #expect(!search.isOpen)
            #expect(controller.pane.composer?.textView.string == "s")
            #expect(controller.pane.composer?.draftKey == TimelineKey(account: open.account.key, room: next, thread: .main))
        } else {
            #expect(controller.searchField.field.stringValue == "s")
            #expect(controller.pane.composer?.textView.string == "")
        }
        let keeper = try #require(controller.draftKeeper)
        let key = TimelineKey(account: open.account.key, room: first, thread: .thread(root: root))
        let saved = try await keeper.draft(for: key).read
        #expect(saved == .saved(DraftsNeverLostCompositionTests.document("Keep this reply")))
        #expect(open.session.shownRoom == next)
        await open.close()
    }

    @Test(arguments: [false, true])
    func aThreadOpenedFromPreviewCannotReplaceTheReplyThatSearchCovered(newQuery: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch(messagesPerRoom: 1)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let first = try #require(controller.threadCard.composer)
        await open.scene.settle { first.draftRestored }
        try #require(window.makeFirstResponder(first.textView))
        first.textView.insertText("Original reply", replacementRange: first.textView.selectedRange())
        let field = controller.searchField
        try #require(window.makeFirstResponder(field.field))
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.driver.confirm() }
        let search = try #require(controller.search)
        await open.scene.settle { search.page.cards.count == 2 }
        let other = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })
        let hit = other.result.record
        await open.scene.settled { search.page.choose(hit.event) }
        await open.scene.settle { open.session.shownRoom == hit.room && search.presenter.chosen }
        try #require(open.session.shownRoom == hit.room)
        #expect(controller.history.current?.room == open.rooms[0])
        let timeline = TimelineKey(account: open.account.key, room: hit.room, thread: .main)
        await open.scene.settled { controller.openThread(hit.event, in: timeline) }
        await open.scene.settle { controller.threadCard.content?.root == hit.event }
        let second = try #require(controller.threadCard.composer)
        await open.scene.settle { second.draftRestored }
        second.textView.insertText("Other reply", replacementRange: second.textView.selectedRange())
        if newQuery {
            let shell = try #require(window as? ShellWindow)
            try #require(shell.shortcuts.perform("navigation.switcher"))
            let input = try #require(window.firstResponder as? NSTextView)
            input.insertText("reply", replacementRange: input.selectedRange())
            window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
            await field.driver.settled()
            await open.commandsSettled()
            #expect(field.driver.panel.isHidden)
            window.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", window, modifiers: .function, code: 125))
            #expect(window.firstResponder === search.page.document)
        } else {
            let back = try #require(search.page.cards.first { $0.result.record.room == open.rooms[0] })
            await open.scene.settled { search.page.choose(back.result.record.event) }
        }
        #expect(!controller.split.isRightCardShown)
        #expect(controller.history.current?.room == open.rooms[0])
        field.escape()
        await open.commandsSettled()
        let restored = ThreadCardCompositionTests.cardIsOpen(open)
        #expect(restored)
        #expect(controller.threadCard.composer?.textView.string == "Original reply")
        #expect(window.firstResponder === controller.threadCard.composer?.textView)
        await open.close()
    }

    /// The restored room is already on screen at launch but no editor has the keyboard.
    /// The first letters after Escape should go straight to the conversation.
    @Test func escapingSearchBeforeTheFirstClickInTheRoomAcceptsTypingImmediately() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let controller = open.window
        let window = try #require(controller.window)
        let field = controller.searchField
        window.makeFirstResponder(nil)
        window.makeFirstResponder(field.field)
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.driver.confirm() }
        let search = try #require(controller.search)
        await open.scene.settle { search.page.cards.count == 2 }

        field.escape()
        let composer = controller.pane.composer?.textView
        let focused = window.firstResponder
        (focused as? NSTextView)?.insertText("r", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = composer?.string
        let query = field.field.stringValue
        await open.close()

        #expect(composer != nil && focused === composer)
        #expect(typed == "r")
        #expect(query.isEmpty)
    }

    /// Focus in the composer, ⌘F, a search, then the results list focused and the field clicked again to refine the
    /// query: Escape gives focus back to the composer, where it was before search opened, not to the list the results
    /// took away.
    @Test func escapeGivesFocusBackAfterTheQueryIsRefinedFromTheResults() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let controller = open.window
        let window = try #require(controller.window)
        let field = controller.searchField
        controller.focus.focus(.mainComposer(room))
        controller.perform(.search)
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.driver.confirm() }
        let search = try #require(controller.search)
        await open.scene.settle { search.page.cards.count == 2 }
        window.makeFirstResponder(search.page.document)
        window.makeFirstResponder(field.field)
        SearchWindowTests.type("message 0", into: field)

        await open.scene.settled { field.escape() }
        let focused = window.firstResponder
        let composer = controller.pane.composer?.textView
        let isOpen = search.isOpen
        await open.close()

        #expect(!isOpen)
        #expect(composer != nil && focused === composer)
    }

    /// The card beside the results carries the 28 pt close circle after its header's actions capsule (3.6.5): the
    /// circle shows while a conversation is beside the results, the header's capsules making room for it; it closes
    /// that card and the results card widens to the content area; choosing a result shows the card and its circle again.
    @Test(arguments: [false, true])
    func besideCardsCloseCircleWidensTheResults(shortcut: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 4 }
        let cards = search.page.cards.filter { $0.result.record.room == open.rooms.last }
        let firstCard = try #require(cards.first)
        let secondCard = try #require(cards.dropFirst().first)
        await open.scene.settled { search.page.choose(firstCard.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && search.presenter.chosen }
        let circle = controller.header.closeControl
        let beside = (
            !circle.isHidden, controller.header.trailingReserve, search.presenter.arrangement,
            search.presenter.host.view.frame.width
        )

        if shortcut {
            let close = try #require(ConversationMenuTests.key(".", .command, in: window))
            #expect(window.performKeyEquivalent(with: close))
        } else {
            circle.performClick(nil)
        }
        window.layoutIfNeeded()
        let closed = (
            search.presenter.arrangement, controller.split.conversationItem.isCollapsed, circle.isHidden,
            controller.header.trailingReserve,
            search.presenter.host.view.frame.width, search.isOpen, window.firstResponder === search.page.document
        )
        await open.scene.settled { search.page.choose(secondCard.result.record.event) }
        await open.scene.settle { search.presenter.chosen }
        let chosenAgain = (search.presenter.arrangement, !circle.isHidden)
        await open.close()

        #expect(beside.0)
        #expect(beside.2 == .beside)
        #expect(closed.0 == .resultsOnly)
        #expect(closed.1)
        #expect(closed.2)
        #expect(closed.3 == 0)
        #expect(closed.4 > beside.3 * 1.5)
        #expect(closed.5 && closed.6)
        #expect(chosenAgain.0 == .beside)
        #expect(chosenAgain.1)
    }

    /// In a right-to-left language the close circle of the card beside the results mirrors with its header (DESIGN.md
    /// 3.0, 3.6.5): it sits at the header's left end, 11 pt from it, with More 8 pt to its right in the room the header
    /// keeps for it, clear of the star at the right end, and it stays at the left end when the window widens.
    @Test func besideCardsCloseCircleMirrorsForRightToLeft() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        let header = controller.header
        header.userInterfaceLayoutDirection = .rightToLeft
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 4 }
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })
        let circle = controller.header.closeControl
        func placed() -> (width: CGFloat, circle: CGRect, more: CGRect, star: CGRect) {
            header.layoutSubtreeIfNeeded()
            return (header.bounds.width, circle.frame, header.more.frame, header.star.frame)
        }

        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && search.presenter.chosen }
        let beside = (search.presenter.arrangement, !circle.isHidden, placed())
        SearchWindowTests.resize(window, to: NSSize(width: 1600, height: 900))
        let widened = (search.presenter.arrangement, placed())
        await open.close()

        let trailing = FabricMetric.headerTrailing
        #expect(beside.0 == .beside)
        #expect(beside.1)
        #expect(beside.2.circle.minX == trailing, "\(beside.2)")
        #expect(beside.2.star.minX > beside.2.width / 2, "\(beside.2)")
        #expect(widened.0 == .beside)
        #expect(widened.1.width > beside.2.width, "\(widened.1) \(beside.2)")
        #expect(widened.1.circle.minX == trailing, "\(widened.1)")
    }

    /// A document whose name matches "photo": photo-notes.pdf in the first room, older than the photos.
    static func photoNotes() -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: "$notes:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.file","body":"photo-notes.pdf","url":"mxc://fabric.test/notes","info":{"mimetype":"application/pdf","size":1234}}"#,
            timestamp: 1_700_000_090_000)
    }
}
