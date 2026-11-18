import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The new results page in the production window (DESIGN.md 3.6.8.3 and 3.6.8.5; spec S14, S18): over the stand-in
/// source holding the same messages the window's store holds, a hit opens beside the results among its conversation's
/// own messages with its matched words marked; Return makes it the window's conversation; Back shows the page again at
/// the same place with the same choice; a filter chosen in the row is written into the toolbar's field.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPageWindowTests {
    /// Mistake: a hit opening somewhere else than its event (no neighbours around it), its words not marked, or Back
    /// building the page anew (scrolled to the top, the choice lost).
    @Test func aHitOpensAmongItsNeighboursAndBackReturnsToTheSamePlace() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let search = try #require(controller.search)
        let page = try await Self.usePage(in: open, query: "message")
        let target = try EventId("$m1-30:fabric.test")
        let neighbours = [try EventId("$m1-29:fabric.test"), try EventId("$m1-31:fabric.test")]

        // Act
        await open.scene.settled { page.choose(target) }
        await open.scene.settle {
            open.session.shownRoom == open.rooms[1] && SearchNavigationTests.rowView(of: target, in: controller.timeline)?.textView.text != nil
        }
        let around = neighbours.map { neighbour in controller.timeline.displayed.contains { $0.id == .item(.event(neighbour)) } }
        let marked = SearchNavigationTests.rowView(of: target, in: controller.timeline)?.textView.matches
        page.scrollOffset = CGPoint(x: 0, y: 400)
        let place = page.scrollOffset
        await open.scene.settled { page.commitChosen() }
        let closedOnReturn = !search.isOpen
        await open.scene.settled { controller.perform(.back) }
        await open.scene.settle { search.isOpen }
        let back = (search.page === page, page.scrollOffset, page.chosen, window.firstResponder === page.document)
        await open.close()

        // Assert
        #expect(around == [true, true])
        #expect(marked == ["message"])
        #expect(place.y == 400)
        #expect(closedOnReturn)
        #expect(back.0)
        #expect(back.1 == place)
        #expect(back.2 == target)
        #expect(back.3)
    }

    /// Mistake: the row keeping a filter of its own that the field does not show (Q9, S14).
    @Test func aFilterChosenInTheRowIsWrittenIntoTheField() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: ManualTimeSource())
        let controller = open.window
        let page = try await Self.usePage(in: open, query: "message")

        // Act
        await open.scene.settled { page.model.toggle(.inThread) }
        let field = controller.searchField.field.stringValue
        await open.close()

        // Assert
        #expect(field == "message is:thread")
    }

    /// Mistake: ⌘G and ⇧⌘G taken by the focused composer, or stepping the wrong way (S20, O11): with focus in the
    /// composer, ⌘G chooses the first result and then the next, ⇧⌘G the previous, each shown beside the results.
    @Test func commandGStepsTheResultsFromTheComposer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: ManualTimeSource())
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        let page = try await Self.usePage(in: open, query: "message")
        let composer = try #require(controller.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let next = try #require(ConversationMenuTests.key("g", [.command], in: window))
        let previous = try #require(ConversationMenuTests.key("g", [.command, .shift], in: window))
        let events = page.cards.prefix(2).map(\.result.record.event)

        // Act
        var chosen: [EventId?] = []
        var taken: [Bool] = []
        for event in [next, next, previous] {
            var answered = false
            await open.scene.settled { answered = window.performKeyEquivalent(with: event) }
            taken.append(answered)
            chosen.append(page.chosen)
        }
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(taken == [true, true, true])
        #expect(chosen == [events[0], events[1], events[0]])
        #expect(shown == page.cards.first?.result.record.room)
    }

    // MARK: Support

    /// Puts the new page in `open`'s window over the messages its store holds and searches `query` from the field.
    static func usePage(in open: OpenWindow, query: String) async throws -> SearchResultsPageController {
        let corpus = try corpus(of: open.rooms, messages: 40)
        let controller = open.window
        await open.scene.settled {
            controller.useSearchResultsPage(source: SearchStandInSource(corpus: corpus), today: { Date(timeIntervalSince1970: 1_700_100_000) }, calendar: utc)
        }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: query) }
        let page = try #require(search.page)
        await open.scene.settle { page.cards.count == 30 }
        return page
    }

    /// The messages `OpenWindow.launch(rooms:messages:)` seeds, as the stand-in's corpus: "message N" from Alice in each
    /// room, a second apart.
    static func corpus(of rooms: [RoomId], messages: Int) throws -> SearchStandInCorpus {
        let alice = AppScene.alice
        let people = [SearchStandInPerson(user: alice, name: "Alice"), SearchStandInPerson(user: AppScene.me, name: "Me")]
        let places = rooms.enumerated().map { index, room in
            SearchStandInRoom(room: room, name: "Room \(index)", alias: "", face: .room, anyoneMayJoin: true, members: 2, encrypted: false)
        }
        let texts = try rooms.enumerated().flatMap { index, room in
            try (0..<messages).map { number in
                SearchStandInMessage(
                    event: try EventId("$m\(index)-\(number):fabric.test"), room: room, sender: alice,
                    sent: Date(timeIntervalSince1970: Double(1_700_000_100_000 + Int64(number) * 1_000) / 1_000), text: "message \(number)")
            }
        }
        return SearchStandInCorpus(me: AppScene.me, people: people, rooms: places, messages: texts, calendar: utc)
    }

    /// UTC.
    static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
}
