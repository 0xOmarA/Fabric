import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// Search's results as a place in the main window (DESIGN.md 3.6.3 to 3.6.6) through the production composition: Back
/// and Forward around the results, a space result choosing its rail tile, the opened event's flash beside the results,
/// Recent Photos, focus after the query is refined, and server search after a guest upgrades.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchNavigationTests {
    /// The person moves quickly down the list: the first conversation's draft restore is slow (held here), the second
    /// conversation opens and is kept, then the first's write lands. The next launch opens on the second, the one the
    /// person stopped on; without the order kept, the first's late write left the earlier conversation.
    @Test func anEarlierOpenWhoseDraftWasSlowerDoesNotKeepItsConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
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

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let kept = await stored()
        let shown = open.session.shownRoom
        await open.close()

        // Assert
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
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 6 }
        search.results.choose(tab: .messages)
        let card = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(card.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let previewed = controller.history.entries.map(\.room)
        let previewRow = open.session.list.room(atRow: open.session.list.table.selectedRow)
        let state = try #require(open.composition.process).uiState.database
        let stored: () async -> StoredSelection? = { try? await SelectionStore(database: state).selection() }
        let account = open.account.key
        await open.scene.settle(untilAsync: { await stored() == open.session.keptSelection.map { .room(account, $0) } })
        let keptAtPreview = await stored()

        // Act
        await open.scene.settled { search.results.insertNewline(nil) }
        await open.scene.settle(untilAsync: { await stored() == open.session.keptSelection.map { .room(account, $0) } })
        let keptAtReturn = await stored()
        let committed = (search.isOpen, open.session.shownRoom, controller.history.entries.map(\.room))
        let listRow = open.session.list.table.selectedRow
        let roomRow = open.session.list.row(of: open.rooms[1])
        let selectedListRoom = open.session.list.room(atRow: listRow)
        await open.scene.settled { controller.perform(.back) }
        let back = (
            search.isOpen, controller.searchField.field.stringValue, search.results.query, search.results.selectedTab, search.results.chosen,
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
        let forward = (search.isOpen, search.results.query, search.results.selectedTab, search.results.chosen, controller.toolbar.navigation.forward)
        await open.scene.settled { controller.perform(.forward) }
        let forwardAgain = (search.isOpen, open.session.shownRoom, controller.history.entries.map(\.room), controller.history.current?.room)
        await open.close()

        // Assert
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
        #expect(back.4 == card.hit.event)
        #expect(back.5 == open.rooms[1])
        #expect(left.0 == false)
        #expect(left.1 == "")
        #expect(left.2 == .enabled)
        #expect(left.3 == [open.rooms[0], open.rooms[1]])
        #expect(left.4 == open.rooms[0])
        #expect(forward.0)
        #expect(forward.1 == "message")
        #expect(forward.2 == .messages)
        #expect(forward.3 == card.hit.event)
        #expect(forward.4 == .enabled)
        #expect(forwardAgain.0 == false)
        #expect(forwardAgain.1 == open.rooms[1])
        #expect(forwardAgain.2 == [open.rooms[0], open.rooms[1]])
        #expect(forwardAgain.3 == open.rooms[1])
    }

    /// While the results are open, Forward never walks the room history behind them: with a conversation ahead in the
    /// history, the toolbar's Forward is disabled and the command changes nothing beside the results, and Escape then
    /// shows the conversation search started from.
    @Test func forwardWhileResultsAreOpenNeverWalksTheHistoryBehindThem() async throws {
        // Arrange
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
        await open.scene.settle { search.results.content?.cards.count == 4 }

        // Act
        let offered = (controller.canPerform(.forward), controller.toolbar.navigation.forward)
        await open.scene.settled { controller.perform(.forward) }
        let afterForward = (search.isOpen, open.session.shownRoom, controller.history.current?.room)
        await open.scene.settled { search.results.cancelOperation(nil) }
        let afterEscape = open.session.shownRoom
        await open.close()

        // Assert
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
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 960, height: 800))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 2 }
        let card = try #require(search.results.content?.cards.first)

        // Act
        await open.scene.settled { search.results.choose(card.hit.event) }
        let replaced = (search.presenter.arrangement, controller.history.canStep(.back), controller.toolbar.navigation.back)
        await open.scene.settled { controller.perform(.back) }
        let returned = (search.presenter.arrangement, controller.toolbar.navigation.back)
        await open.close()

        // Assert
        #expect(replaced.0 == .conversationOnly)
        #expect(replaced.1 == false)
        #expect(replaced.2 == .enabled)
        #expect(returned.0 == .resultsOnly)
        #expect(returned.1 == .enabled)
    }

    /// Choosing a space result closes search and chooses the space's rail tile: the list shows the space's
    /// conversations, the tile is ringed and no rail tab is selected.
    @Test func spaceResultChoosesTheSpaceTile() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, space: "Glass Studio", spaceChildren: [0])
        let space = try RoomId("!space:fabric.test")
        await open.scene.settled { open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "Glass") }
        await open.scene.settle { Self.row(of: space, in: search.results) != nil }
        let row = try #require(Self.row(of: space, in: search.results))

        // Act
        await open.scene.settled { search.results.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        let filter = open.session.listModel.filter
        let ringed = open.session.rail.chosen
        let tab = open.window.shell.rail.chosenTab
        let isOpen = search.isOpen
        let text = open.window.searchField.field.stringValue
        await open.close()

        // Assert
        #expect(filter == .space(space))
        #expect(ringed == space)
        #expect(tab == nil)
        #expect(!isOpen)
        #expect(text == "")
    }

    /// The row of `room`'s conversation result in the results list, if one shows.
    static func row(of room: RoomId, in results: SearchResultsViewController) -> Int? {
        results.items.firstIndex { item in
            if case .conversation(let conversation) = item { conversation.room == room } else { false }
        }
    }

    /// A message result opens its conversation beside the results on a window centred on the event; once its row
    /// shows it flashes `jumpFlashTint` with its bar for 1 s on the window's clock (still flashing a millisecond
    /// before), and then the row shows nothing of it: no tint and no bar, its pixels those of the same row never flashed
    /// (the owner's report of 2026-11-17: a highlight that never stops). The matched words stay marked throughout, and
    /// so once the window's appearance restyles the timeline; choosing another result (in the other conversation) moves
    /// the jump to it.
    @Test func openingAResultFlashesTheEventBesideTheResults() async throws {
        // Arrange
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
        await open.scene.settle { search.results.content?.cards.map(\.hit.event).sorted { $0.rawValue < $1.rawValue } == [other, target] }

        // Act
        await open.scene.settled { search.results.choose(target) }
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
        // The same row with its matched words marked and no flash yet: a row never flashed.
        view.showJump(.waiting, marks: ["message", "20"], options: DisplayOptions())
        let unflashedPixels = try Self.pixels(of: view)
        view.showJump(.ended, marks: ["message", "20"], options: DisplayOptions())
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
        await open.scene.settle { Self.rowView(of: target, in: controller.timeline)?.textView.text != nil }
        let restyled = Self.rowView(of: target, in: controller.timeline).map { ($0.jumpFlash, $0.textView.matchedRanges.count) }
        await open.scene.settled { search.results.choose(other) }
        await open.scene.settle { controller.timeline.displayed.contains { $0.id == .item(.event(other)) } }
        let moved = controller.timeline.searchJump?.event
        await open.close()

        // Assert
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
        let rep = try GalleryRenderer.blankBitmap(size: view.bounds.size)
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

    /// Focus in the composer, ⌘F, a search, then the results list focused and the field clicked again to refine the
    /// query: Escape gives focus back to the composer, where it was before search opened, not to the list the results
    /// took away.
    @Test func escapeGivesFocusBackAfterTheQueryIsRefinedFromTheResults() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window)
        let field = controller.searchField
        controller.focus.focus(.mainComposer(open.rooms[0]))
        controller.perform(.search)
        SearchWindowTests.type("message", into: field)
        await open.scene.settled { field.act(on: 0) }
        let search = try #require(controller.search)
        await open.scene.settle { search.results.content?.cards.count == 2 }
        window.makeFirstResponder(search.results.table)
        window.makeFirstResponder(field.field)
        SearchWindowTests.type("message 0", into: field)

        // Act
        await open.scene.settled { field.escape() }
        let focused = window.firstResponder
        let composer = controller.pane.composer?.textView
        let isOpen = search.isOpen
        await open.close()

        // Assert
        #expect(!isOpen)
        #expect(composer != nil && focused === composer)
    }

    /// The card beside the results carries the 28 pt close circle after its header's actions capsule (3.6.5): the
    /// circle shows while a conversation is beside the results, the header's capsules making room for it; it closes
    /// that card and the results card widens to the content area; choosing a result shows the card and its circle again.
    @Test func besideCardsCloseCircleWidensTheResults() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 4 }
        let cards = try #require(search.results.content?.cards.filter { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(cards[0].hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let circle = search.besideClose
        let beside = (
            controller.header.subviews.contains(circle), controller.header.trailingReserve, search.presenter.arrangement,
            search.presenter.host.view.frame.width
        )

        // Act
        circle.button.performClick(nil)
        window.layoutIfNeeded()
        let closed = (
            search.presenter.arrangement, controller.split.conversationItem.isCollapsed, !controller.header.subviews.contains(circle),
            controller.header.trailingReserve,
            search.presenter.host.view.frame.width, search.isOpen
        )
        await open.scene.settled { search.results.choose(cards[1].hit.event) }
        let chosenAgain = (search.presenter.arrangement, controller.header.subviews.contains(circle))
        await open.close()

        // Assert
        #expect(beside.0)
        #expect(beside.1 == SearchBesideCloseView.side + SearchBesideCloseView.gap)
        #expect(beside.2 == .beside)
        #expect(closed.0 == .resultsOnly)
        #expect(closed.1)
        #expect(closed.2)
        #expect(closed.3 == 0)
        #expect(closed.4 > beside.3 * 1.5)
        #expect(closed.5)
        #expect(chosenAgain.0 == .beside)
        #expect(chosenAgain.1)
    }

    /// In a right-to-left language the close circle of the card beside the results mirrors with its header (DESIGN.md
    /// 3.0, 3.6.5): it sits at the header's left end, 11 pt from it, with More 8 pt to its right in the room the header
    /// keeps for it, clear of the star at the right end, and it stays at the left end when the window widens.
    @Test func besideCardsCloseCircleMirrorsForRightToLeft() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        let header = controller.header
        header.userInterfaceLayoutDirection = .rightToLeft
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 4 }
        let card = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        let circle = search.besideClose
        func placed() -> (width: CGFloat, circle: CGRect, more: CGRect, star: CGRect) {
            header.layoutSubtreeIfNeeded()
            return (header.bounds.width, circle.frame, header.more.frame, header.star.frame)
        }

        // Act
        await open.scene.settled { search.results.choose(card.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let beside = (search.presenter.arrangement, header.subviews.contains(circle), placed())
        SearchWindowTests.resize(window, to: NSSize(width: 1600, height: 900))
        let widened = (search.presenter.arrangement, placed())
        await open.close()

        // Assert
        let trailing = FabricMetric[.headerTrailing]
        #expect(beside.0 == .beside)
        #expect(beside.1)
        #expect(beside.2.circle.minX == trailing, "\(beside.2)")
        #expect(beside.2.more.minX == beside.2.circle.maxX + SearchBesideCloseView.gap, "\(beside.2)")
        #expect(beside.2.star.minX > beside.2.width / 2, "\(beside.2)")
        #expect(widened.0 == .beside)
        #expect(widened.1.width > beside.2.width, "\(widened.1) \(beside.2)")
        #expect(widened.1.circle.minX == trailing, "\(widened.1)")
        #expect(widened.1.more.minX == widened.1.circle.maxX + SearchBesideCloseView.gap, "\(widened.1)")
    }

    /// Photo results can be opened (3.6.5): the Files tab lists its files in the results' order, so the document
    /// "photo-notes.pdf", where "photo" is a whole word, comes before the photos "photo0.png" to "photo2.png", where it
    /// only begins a word (DC 14.5 "Order", the interim of the search spec's O1), and draws the photos as a row of
    /// tiles; a click on a tile chooses that photo and shows its message beside the results with the tile marked, →
    /// chooses the next photo, Space opens the chosen photo in the media viewer (DESIGN.md C71) and the document in Quick
    /// Look over the tab's documents, and Return makes the chosen photo's message the window's conversation.
    @Test func photoResultsOpenTheirMessageTheViewerAndQuickLookForDocuments() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: (0..<3).map { Self.image($0) } + [Self.photoNotes()])
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "photo") }
        search.results.choose(tab: .files)
        await open.scene.settle { search.results.tabFiles.count == 4 }
        let files = search.results.tabFiles
        let tilesRow = try #require(search.results.items.firstIndex { if case .visuals = $0 { true } else { false } })
        let documentRow = try #require(search.results.items.firstIndex { if case .document = $0 { true } else { false } })
        let tiles = try #require(search.results.table.rowView(atRow: tilesRow, makeIfNecessary: true) as? SearchVisualsRowView)

        // Act
        await open.scene.settled { _ = tiles.tile(at: 1)?.accessibilityPerformPress() }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let clicked = (search.results.chosen, search.results.table.selectedRow, tiles.chosen, search.isOpen)
        await open.scene.settled { search.results.moveRight(nil) }
        let stepped = search.results.chosen
        let space = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        await open.scene.settled { search.results.table.keyDown(with: space) }
        let viewer = MediaViewer.showing(in: window)
        let photoView = (viewer?.sequence.current.id, controller.statistics.quickLookSeries.isEmpty)
        viewer?.close()
        await open.scene.settled { search.results.table.selectRowIndexes(IndexSet(integer: documentRow), byExtendingSelection: false) }
        await open.scene.settled { search.results.table.keyDown(with: space) }
        let documentLook = controller.statistics.quickLookSeries.last
        await open.scene.settled { search.results.table.selectRowIndexes(IndexSet(integer: tilesRow), byExtendingSelection: false) }
        await open.scene.settled { search.results.insertNewline(nil) }
        let committed = (search.isOpen, open.session.shownRoom, controller.history.current?.room)
        await open.close()

        // Assert
        #expect(files.count == 4)
        #expect(files.first?.event == (try EventId("$notes:fabric.test")))
        #expect(documentRow < tilesRow)
        #expect(clicked.0 == files[2].event)
        #expect(clicked.1 == tilesRow)
        #expect(clicked.2 == files[2].event)
        #expect(clicked.3)
        #expect(stepped == files[3].event)
        #expect(photoView.0 == files[3].event && photoView.1)
        #expect(documentLook?.entries.map(\.id) == [files[0].event])
        #expect(documentLook?.index == 0)
        #expect(committed.0 == false)
        #expect(committed.1 == open.rooms[0])
        #expect(committed.2 == open.rooms[0])
    }

    /// A double-click on a file opens it and leaves the results open, as Space does: the document row (first in the
    /// list: "photo" is a whole word of its name, DC 14.5 "Order") in Quick Look over the tab's documents, a photo tile
    /// (its first click choosing it) and the row of photos around its tiles (the photo chosen there) in the media viewer
    /// (C71); none of them makes the file's message the window's conversation.
    @Test func doubleClickOnAFileOpensItNotItsMessage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: (0..<3).map { Self.image($0) } + [Self.photoNotes()])
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "photo") }
        search.results.choose(tab: .files)
        await open.scene.settle { search.results.tabFiles.count == 4 }
        let files = search.results.tabFiles
        let tilesRow = try #require(search.results.items.firstIndex { if case .visuals = $0 { true } else { false } })
        let documentRow = try #require(search.results.items.firstIndex { if case .document = $0 { true } else { false } })
        let tiles = try #require(search.results.table.rowView(atRow: tilesRow, makeIfNecessary: true) as? SearchVisualsRowView)
        let tile = try #require(tiles.tile(at: 2))
        let click = { (count: Int) in
            try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: count, pressure: 1))
        }

        // Act
        await open.scene.settled { search.results.doubleClick(row: documentRow) }
        let onDocument = (controller.statistics.quickLookSeries.last?.index, search.isOpen, controller.history.current?.room)
        let first = try click(1)
        let second = try click(2)
        await open.scene.settled { tile.mouseDown(with: first) }
        await open.scene.settled { tile.mouseDown(with: second) }
        let onTile = (MediaViewer.showing(in: window)?.sequence.current.id, search.isOpen, search.results.chosen)
        MediaViewer.showing(in: window)?.close()
        await open.scene.settled { search.results.doubleClick(row: tilesRow) }
        let onRow = (MediaViewer.showing(in: window)?.sequence.current.id, search.isOpen, controller.statistics.quickLookSeries.count)
        MediaViewer.showing(in: window)?.close()
        await open.close()

        // Assert
        #expect(onDocument.0 == 0)
        #expect(onDocument.1)
        #expect(onDocument.2 == open.rooms[1])
        #expect(onTile.0 == files[3].event)
        #expect(onTile.1)
        #expect(onTile.2 == files[3].event)
        #expect(onRow.0 == files[3].event)
        #expect(onRow.1)
        #expect(onRow.2 == 1)
    }

    /// The focused, empty field shows Recent Photos from the conversations opened last: one row of six of the eight
    /// images, newest first, with Show More, which grows the section to all eight; a click on a photo opens Quick Look
    /// over the section's eight photos from that one, and so does Space on the photo the keyboard is on (↓ past the
    /// recent conversations, then →, the panel shown again after the click's Quick Look cleared the field), the field
    /// keeping no space.
    @Test func searchSuggestionsShowRecentPhotosAndShowMoreGrowsThem() async throws {
        // Arrange
        let images = (0..<8).map { Self.image($0) }
        let open = try await OpenWindow.launch(rooms: 1, extra: images)
        try await open.showRoomWithRows(open.rooms[0])
        let field = open.window.searchField
        let newest = try (0..<8).reversed().map { try EventId("$photo\($0):fabric.test") }

        // Act
        open.window.perform(.search)
        await open.scene.settle { field.recentPhotoList.count == 8 && field.suggestions.photosRow != nil }
        let collapsed = (Self.photos(in: field.content), field.suggestions.showMoreLink != nil, field.suggestions.photosRow?.photos.map(\.event))
        field.suggestions.showMoreLink?.performClick(nil)
        let expanded = (Self.photos(in: field.content), field.suggestions.showMoreLink != nil)
        let first = try #require(field.suggestions.photosRow?.photos.first)
        let third = try #require(field.suggestions.photosRow?.photos.dropFirst(2).first)
        field.suggestions.photosRow?.press(third)
        let clicked = open.window.statistics.quickLookSeries
        field.refresh()
        for _ in 0...field.content.selectableCount {
            _ = field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
        }
        _ = field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveRight(_:)))
        let focus = field.suggestions.photoFocus
        field.field.stringValue = " "
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        let series = open.window.statistics.quickLookSeries
        let typed = field.field.stringValue
        await open.close()

        // Assert
        #expect(collapsed.0?.count == 6)
        #expect(collapsed.0?.expanded == false)
        #expect(collapsed.1)
        #expect(collapsed.2 == Array(newest.prefix(6)))
        #expect(expanded.0?.count == 8)
        #expect(expanded.0?.expanded == true)
        #expect(!expanded.1)
        #expect(first.event == newest[0])
        #expect(clicked.count == 1)
        #expect(clicked.first?.entries.map(\.id) == newest)
        #expect(clicked.first?.index == 2)
        #expect(focus == 1)
        #expect(series.count == 2)
        #expect(series.last?.entries.map(\.id) == newest)
        #expect(series.last?.index == 1)
        #expect(typed.isEmpty)
    }

    /// The photos the panel lists and whether the section is grown, when it shows Recent Photos.
    static func photos(in content: SearchSuggestionsContent) -> (count: Int, expanded: Bool)? {
        guard case .recents(_, let photos, let expanded) = content, !photos.isEmpty else {
            return nil
        }
        return (photos.count, expanded)
    }

    /// A document whose name matches "photo": photo-notes.pdf in the first room, older than the photos.
    static func photoNotes() -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: "$notes:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.file","body":"photo-notes.pdf","url":"mxc://fabric.test/notes","info":{"mimetype":"application/pdf","size":1234}}"#,
            timestamp: 1_700_000_090_000)
    }

    /// Image `index` of room 0, one second after the one before it.
    static func image(_ index: Int) -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: "$photo\(index):fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"photo\#(index).png","url":"mxc://fabric.test/photo\#(index)","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#,
            timestamp: 1_700_000_100_000 + Int64(index) * 1_000)
    }

    /// A guest's search offers no server search; once the registry makes it a full account the window, not rebuilt,
    /// offers it: the open results search again with the server's row, and the card names the server.
    @Test func searchAfterAGuestUpgradesOffersTheServerSearch() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: room, body: "budget review", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
        }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "budget") }
        await open.scene.settle { search.results.displayed.count == 1 && search.results.statusText == nil }
        let asGuest = (search.results.serverOffer, search.results.server)
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(open.account.key) else {
            Issue.record("the guest has no row")
            await open.close()
            return
        }

        // Act
        _ = try await registry.transitionAccess(open.account.key, from: row.sequence, to: .member)
        await open.scene.settle { open.session.capabilities.current.tokenAccess == .member && search.results.serverOffer == .enabled }
        let asMember = (search.results.serverOffer, search.results.server, search.isOpen)
        await open.close()

        // Assert
        #expect(asGuest.0 == .hidden)
        #expect(asGuest.1 == .guest)
        #expect(asMember.0 == .enabled)
        #expect(asMember.1 == .full(server: "fabric.test"))
        #expect(asMember.2)
    }
}
