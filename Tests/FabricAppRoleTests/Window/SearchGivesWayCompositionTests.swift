import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Every way of going somewhere leaves the search results (DESIGN.md 3.6.6; the owner's report of 2026-11-18 17:41:
/// with the results shown, a click on Home, DMs or Mentions did nothing and only the back arrow left them), in the
/// production window. From a shown results page (the query typed, the Messages tab chosen, the list scrolled) each way
/// is taken: the rail's Home, DMs, Mentions and a space tile clicked, each also by its ⌃⌘ key and by its View or Go menu
/// item, a conversation chosen in the list, and a message link followed. After it the results are out of the window,
/// the field is empty, the content area shows where the way goes (the conversation search started from for a view or
/// a space, the conversation or message chosen otherwise) and exactly the rail tile of what the window shows is lit;
/// Back then shows the results again as they were: the text, the tab and the scroll place, as Slack's Back does.
/// The window holds the two spaces of `RailActiveTileCompositionTests`, whose rail readers this test uses: Work holds
/// the first room, Play the second.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchGivesWayCompositionTests {
    /// A way of going somewhere.
    enum Way: String, CaseIterable, CustomStringConvertible {
        case homeClick, dmsClick, mentionsClick, spaceClick
        case homeKey, dmsKey, mentionsKey, spaceKey
        case homeMenu, dmsMenu, mentionsMenu, spaceMenu
        case listConversation, messageLink

        var description: String { rawValue }

        /// The rail choice and its route, for a way through the rail or its keys and menu items.
        var rail: (choice: RailActiveTileCompositionTests.Choice, route: RailActiveTileCompositionTests.Route)? {
            switch self {
            case .homeClick: (.home, .click)
            case .dmsClick: (.dms, .click)
            case .mentionsClick: (.mentions, .click)
            case .spaceClick: (.work, .click)
            case .homeKey: (.home, .keyboard)
            case .dmsKey: (.dms, .keyboard)
            case .mentionsKey: (.mentions, .keyboard)
            case .spaceKey: (.work, .keyboard)
            case .homeMenu: (.home, .menu)
            case .dmsMenu: (.dms, .menu)
            case .mentionsMenu: (.mentions, .menu)
            case .spaceMenu: (.work, .menu)
            case .listConversation, .messageLink: nil
            }
        }
    }

    @Test(arguments: Way.allCases)
    func everyWayOfGoingSomewhereLeavesTheResultsAndBackShowsThemAgain(_ way: Way) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 12, space: "Work", spaceChildren: [0]) { scene, account in
            try await scene.join(
                [SceneRoom(room: try RoomId("!play:fabric.test"), name: "Play", children: [try RoomId("!room1:fabric.test")])], in: account.key)
        }
        await open.scene.settle { open.session.rail.displayed.count == 2 }
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let content = try #require(window.contentView)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 24 }
        await open.scene.settled { search.results.choose(tab: .messages) }
        search.results.view.layoutSubtreeIfNeeded()
        search.results.scrollOffset = CGPoint(x: 0, y: 240)
        let scrolled = search.results.scrollOffset
        let opened = (search.isOpen, search.results.view.isDescendant(of: content))

        // Act
        if let rail = way.rail {
            try await RailActiveTileCompositionTests.choose(rail.choice, by: rail.route, in: open)
        } else if way == .listConversation {
            let row = try #require(open.session.list.rows.firstIndex { $0.item?.id == open.rooms[1] })
            await open.scene.settled { open.session.list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        } else {
            let event = try EventId("$m1-3:fabric.test")
            await open.scene.settled { controller.navigate(to: .event(open.account.key, open.rooms[1], event, .main)) }
        }
        await open.scene.settle { !search.isOpen && open.session.shownRoom == (way.rail == nil ? open.rooms[1] : open.rooms[0]) }
        let left = (
            open: search.isOpen, inWindow: search.results.view.isDescendant(of: content), text: controller.searchField.field.stringValue,
            room: open.session.shownRoom, shown: RailActiveTileCompositionTests.shown(in: open),
            drawn: RailActiveTileCompositionTests.drawnActive(in: open), back: controller.toolbar.navigation.back
        )
        await open.scene.settled { controller.perform(.back) }
        search.results.view.layoutSubtreeIfNeeded()
        let back = (
            open: search.isOpen, inWindow: search.results.view.isDescendant(of: content), text: controller.searchField.field.stringValue,
            query: search.results.query, tab: search.results.selectedTab, scroll: search.results.scrollOffset
        )
        await open.close()

        // Assert
        let goes = way.rail?.choice ?? .home
        #expect(opened.0 && opened.1)
        #expect(scrolled.y > 0, "the results list did not scroll: \(scrolled)")
        #expect(!left.open, "\(way): the results stayed open")
        #expect(!left.inWindow, "\(way): the results card is still in the window")
        #expect(left.text == "")
        #expect(left.room == (way.rail == nil ? open.rooms[1] : open.rooms[0]))
        #expect(left.shown == goes)
        #expect(left.drawn == [goes])
        #expect(left.back == .enabled)
        #expect(back.open, "\(way): Back did not show the results again")
        #expect(back.inWindow)
        #expect(back.text == "message")
        #expect(back.query == "message")
        #expect(back.tab == .messages)
        #expect(back.scroll == scrolled)
    }
}
