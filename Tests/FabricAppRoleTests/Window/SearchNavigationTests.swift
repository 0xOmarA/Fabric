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
    /// Return on a result makes its conversation the window's (its list row selected, search closed); Back shows the
    /// results again with their query, tab and chosen result; Back again leaves them as Escape does (the conversation
    /// search started from shows again, not the history's previous room); Forward shows them again. A chosen result
    /// beside the results is no visit of Back's history; Return's conversation is.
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

        // Act
        await open.scene.settled { search.results.insertNewline(nil) }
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
        let left = (search.isOpen, controller.searchField.field.stringValue, controller.toolbar.navigation.forward)
        await open.scene.settled { controller.perform(.forward) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let forward = (search.isOpen, search.results.query, search.results.selectedTab, search.results.chosen)
        await open.close()

        // Assert
        #expect(previewed == [open.rooms[0]])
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
        #expect(forward.0)
        #expect(forward.1 == "message")
        #expect(forward.2 == .messages)
        #expect(forward.3 == card.hit.event)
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
    /// before, resting after), the matched words marked throughout, and still so once the window's appearance restyles
    /// the timeline; choosing another result (in the other conversation) moves the jump to it.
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
        await open.scene.settle { controller.timeline.searchJump?.phase == .resting }
        let rested = (view.jumpFlash, view.textView.matches, view.jumpTintColour?.alpha ?? 0, view.showsJumpBar)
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
        #expect(rested.0 == .resting)
        #expect(rested.1 == ["message", "20"])
        #expect(rested.2 > 0 && rested.2 < flashing.4)
        #expect(!rested.3)
        #expect(restyled?.0 == .resting)
        #expect(restyled?.1 == 2)
        #expect(moved == other)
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

    /// The focused, empty field shows Recent Photos from the conversations opened last: one row of six of the eight
    /// images, newest first, with Show More, which grows the section to all eight; a click on a photo opens it.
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
        field.suggestions.photosRow?.press(first)
        await open.scene.settle { open.window.statistics.mediaOpens == 1 }
        let opens = open.window.statistics.mediaOpens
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
        #expect(opens == 1)
    }

    /// The photos the panel lists and whether the section is grown, when it shows Recent Photos.
    static func photos(in content: SearchSuggestionsContent) -> (count: Int, expanded: Bool)? {
        guard case .recents(_, let photos, let expanded) = content, !photos.isEmpty else {
            return nil
        }
        return (photos.count, expanded)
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
