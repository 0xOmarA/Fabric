import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// Search in the main window (DESIGN.md 3.6) through the production composition: ⌘F's focus, the results card beside
/// the chosen result's conversation, Find in Conversation's scope, and Escape restoring what search covered.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchWindowTests {
    /// ⌘F makes the toolbar's field first responder inside the shortcut handler, so twenty keys posted in the same
    /// main-actor turn, with no wait, all reach the field in order.
    @Test func twentyFastKeysAfterCommandFAllReachTheSearchField() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = try #require(open.window.window)
        let keys = Array("abcdefghijklmnopqrst").map(String.init)

        // Act
        open.window.perform(.search)
        for key in keys {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
            window.sendEvent(event)
        }
        let typed = open.window.searchField.field.stringValue
        await open.close()

        // Assert
        #expect(typed == keys.joined())
    }

    /// Search started from the Mentions tab, with the conversation read mid-history and its composer focused: choosing
    /// a result shows another conversation beside the results; Escape closes them, and the rail stays on Mentions, the
    /// list keeps its filter, and the conversation shows again in its main timeline, read where it was (the event that
    /// was at the middle of the visible rows is there again), with its composer focused.
    @Test func searchFromMentionsReturnsToMentionsOnEscape() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 40)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let rail = window.shell.rail
        rail.choose(.mentions)
        rail.onTab(.mentions)
        let filter = open.session.listModel.filter
        let read = try Self.scrollToMiddle(of: window)
        window.focus.focus(.mainComposer(open.rooms[0]))
        window.perform(.search)
        let search = try #require(window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.contains { $0.hit.room == open.rooms[1] } == true }
        let other = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(other.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let beside = window.split.splitViewItems.map(\.viewController)

        // Act
        await open.scene.settled { window.searchField.escape() }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] && window.timeline.displayed.contains { $0.id == .item(.event(read)) } }
        let middle = Self.middleRow(of: window)
        let tab = rail.chosenTab
        let listFilter = open.session.listModel.filter
        let thread = open.session.shownThread
        let focused = window.window?.firstResponder
        let composer = window.pane.composer?.textView
        let after = window.split.splitViewItems.count
        let isOpen = search.isOpen
        let text = window.searchField.field.stringValue
        await open.close()

        // Assert
        #expect(beside[1] === search.presenter.host)
        #expect(after == 3)
        #expect(!isOpen)
        #expect(text == "")
        #expect(tab == .mentions)
        #expect(listFilter == filter)
        #expect(thread == .main)
        #expect(middle == .item(.event(read)))
        #expect(composer != nil && focused === composer)
    }

    /// The window's account changes while the results card is open (the field scoped by Find in Conversation): the new
    /// account's session shows none of the old account's search. No conversation is shown again, so Back gains no
    /// entry; the field is empty, unscoped and names the account again; the old results are closed.
    @Test func switchingAccountsWithResultsOpenLeavesTheNewAccountAlone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 2 }
        let other = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(other.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        open.window.findInConversation()
        let visits = open.window.history.entries.count
        let field = open.window.searchField

        // Act
        await open.scene.settled { open.window.show(session: open.session) }
        let entries = open.window.history.entries.count
        let state = (field.field.stringValue, field.scope, field.field.placeholderString)
        let replaced = open.window.search !== search
        let isOpen = search.isOpen
        await open.close()

        // Assert
        #expect(entries == visits)
        #expect(state.0 == "")
        #expect(state.1 == .everywhere)
        #expect(state.2 == "Search all of \u{2068}fabric.test\u{2069}")
        #expect(replaced)
        #expect(!isOpen)
    }

    /// The field and the scope control name the conversation searched, not the one beside the results: the control's
    /// second segment, chosen with another conversation shown, scopes the field to the conversation search started in;
    /// Find in Conversation while the results are open offers the shown conversation in the control and selects it.
    @Test func scopeControlAndFieldNameTheConversationSearched() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        let field = open.window.searchField
        let scope = search.results.header.scope
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 2 }
        let other = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(other.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }

        // Act
        scope.selectedSegment = 1
        await open.scene.settled { _ = scope.sendAction(scope.action, to: scope.target) }
        await open.scene.settle { search.results.content?.cards.map(\.hit.room) == [open.rooms[0]] }
        let scoped = (field.field.placeholderAttributedString?.string, field.scopeName?.text)
        open.window.findInConversation()
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        await open.scene.settled { field.act(on: 0) }
        await open.scene.settle { search.results.content?.cards.map(\.hit.room) == [open.rooms[1]] }
        let label = scope.label(forSegment: 1)
        let selected = scope.selectedSegment
        await open.close()

        // Assert
        #expect(scoped.0 == "Search in \u{2068}\u{FFFC}Room 0\u{2069}")
        #expect(scoped.1 == "Room 0")
        #expect(label?.contains("Room 1") == true)
        #expect(selected == 1)
    }

    /// A thread reply found by search opens in its thread: choosing its card shows the thread beside the results (the
    /// thread card is closed while they are open), and Return opens it as a notification of it does, the conversation's
    /// main timeline with the thread card on the thread (3.8); `ThreadCardNavigationCompositionTests` pins the card's
    /// selection of the reply on that path.
    @Test func threadReplyResultOpensInItsThread() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let root = try EventId("$root:fabric.test")
        let reply = SceneMessage(
            room: room, id: "$reply:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"zebra reply","m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}"#,
            timestamp: 1_700_000_300_000)
        let open = try await OpenWindow.launch(
            rooms: 1, extra: [SceneMessage.text(root.rawValue, in: room, body: "thread root", at: 1_700_000_200_000), reply])
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "zebra") }
        await open.scene.settle { search.results.content?.cards.count == 1 }
        let card = try #require(search.results.content?.cards.first)

        // Act
        await open.scene.settled { search.results.choose(card.hit.event) }
        await open.scene.settle { open.session.shownRoom == room }
        let chosen = open.session.shownThread
        await open.scene.settled { search.results.insertNewline(nil) }
        let window = open.window
        await open.scene.settle { window.inspector.content == .thread(room, root: root) }
        let committed = (open.session.shownThread, window.inspector.content, window.split.isRightCardShown)
        let isOpen = search.isOpen
        await open.close()

        // Assert
        #expect(card.thread == .thread(root: root))
        #expect(chosen == .thread(root: root))
        #expect(committed.0 == .main)
        #expect(committed.1 == .thread(room, root: root))
        #expect(committed.2)
        #expect(!isOpen)
    }

    /// The results card's width beside a chosen result follows the content area after an account switch: half of it,
    /// clamped to 400 to 600 pt, as the window widens and as it narrows (leaving the conversation card its 400 pt). With
    /// the list pane given way to the results, the content area is the window less the rail, so half of it is within 400
    /// to 600 pt from 1100 to 1280 pt. When the person shows the list pane in a 1000 pt window, the list pane keeps its
    /// 200 pt and the results card and the conversation card cannot both keep 400 beside it, so the chosen conversation
    /// takes the results' place, as below 980 pt, and no pane is squeezed.
    @Test func resultsCardFollowsTheContentAreasWidth() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let controller = open.window
        let window = try #require(controller.window)
        await open.scene.settled { controller.show(session: open.session) }
        Self.resize(window, to: NSSize(width: 1440, height: 900))
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { !(search.results.content?.cards.isEmpty ?? true) }
        let card = try #require(search.results.content?.cards.first)
        await open.scene.settled { search.results.choose(card.hit.event) }
        Self.resize(window, to: NSSize(width: 1100, height: 900))
        let standard = (search.presenter.host.view.frame.width, Self.expectedWidth(of: controller))

        // Act
        Self.resize(window, to: NSSize(width: 1280, height: 900))
        let wide = (search.presenter.host.view.frame.width, Self.expectedWidth(of: controller))
        Self.resize(window, to: NSSize(width: 1000, height: 800))
        let narrow = (search.presenter.host.view.frame.width, Self.expectedWidth(of: controller))
        let conversation = controller.split.conversationItem.viewController.view.frame.width
        let hiddenForSearch = controller.split.listItem.isCollapsed
        controller.split.toggleListPane()
        Self.resize(window, to: NSSize(width: 1000, height: 800))
        let shownList = (
            arrangement: search.presenter.arrangement, list: controller.split.listItem.viewController.view.frame.width,
            conversation: controller.split.conversationItem.viewController.view.frame.width)
        let listShown = !controller.split.listItem.isCollapsed
        await open.close()

        // Assert
        #expect(abs(standard.0 - standard.1) < 0.5, "\(standard)")
        #expect(abs(wide.0 - wide.1) < 0.5, "\(wide)")
        #expect(wide.1 > standard.1)
        #expect(abs(narrow.0 - narrow.1) < 0.5, "\(narrow)")
        #expect(narrow.1 < standard.1)
        #expect(conversation >= MainSplitViewController.contentMinimum)
        #expect(hiddenForSearch)
        #expect(listShown)
        #expect(shownList.arrangement == .conversationOnly, "\(shownList)")
        #expect(shownList.list >= MainSplitViewController.listMinimum)
        #expect(shownList.conversation >= MainSplitViewController.contentMinimum)
    }

    /// The results take the list pane's place, as current Slack's results replace its sidebar (3.6.3): while they are
    /// open the list pane is hidden and the results card starts at the rail's edge, the toolbar's field staying where it
    /// was; Escape brings the list pane back at its width. A list pane the person hid before searching stays hidden.
    @Test func resultsTakeTheListPanesPlaceAndGiveItBack() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let controller = open.window
        let window = try #require(controller.window)
        Self.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        let field = controller.toolbar.band.searchField
        let before = (list: controller.split.listItem.viewController.view.frame.width, field: field.convert(field.bounds, to: nil).minX)

        // Act
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { !(search.results.content?.cards.isEmpty ?? true) }
        Self.resize(window, to: NSSize(width: 1440, height: 900))
        let card = search.presenter.host.card
        let during = (
            hidden: controller.split.listItem.isCollapsed, cardLeading: card.convert(card.bounds, to: nil).minX,
            field: field.convert(field.bounds, to: nil).minX
        )
        await open.scene.settled { controller.searchField.escape() }
        Self.resize(window, to: NSSize(width: 1440, height: 900))
        let after = (hidden: controller.split.listItem.isCollapsed, list: controller.split.listItem.viewController.view.frame.width)
        controller.split.toggleListPane()
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { !(search.results.content?.cards.isEmpty ?? true) }
        await open.scene.settled { controller.searchField.escape() }
        let hiddenByPerson = controller.split.listItem.isCollapsed
        await open.close()

        // Assert
        #expect(before.list == MainSplitViewController.listWidth)
        #expect(during.hidden)
        #expect(during.cardLeading == FabricMetric[.railWidth], "\(during)")
        #expect(during.field == before.field, "\(during) against \(before)")
        #expect(!after.hidden)
        #expect(after.list == before.list)
        #expect(hiddenByPerson)
    }

    /// The placeholder names the user once another signed-in account is on the same server, read from the registry's
    /// signed-in accounts (not the sessions opened so far), and again whenever the registry changes.
    @Test func searchPlaceholderNamesTheUserWhenAnotherSignedInAccountSharesTheServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.commandsSettled()
        let field = open.window.searchField.field
        let alone = field.placeholderString
        let registry = await open.window.signedInUsers()

        // Act
        open.window.signedInUsers = { [AppScene.me, try! UserId("@noor:fabric.test")] }
        open.window.accountsChanged()
        await open.commandsSettled()
        let shared = field.placeholderString
        open.window.signedInUsers = { [AppScene.me, try! UserId("@noor:other.example")] }
        open.window.accountsChanged()
        await open.commandsSettled()
        let elsewhere = field.placeholderString
        await open.close()

        // Assert
        #expect(registry == [AppScene.me])
        #expect(alone == "Search all of \u{2068}fabric.test\u{2069}")
        #expect(shared == "Search \u{2068}@me:fabric.test\u{2069}")
        #expect(elsewhere == alone)
    }

    /// A guest is offered "Message @user:server" only for a person it has a direct conversation with: none for Bob,
    /// with whom it has none, and the row for Carol, whose direct conversation the account holds.
    @Test func messageRowIsOfferedToAGuestOnlyWithADirectConversation() async throws {
        // Arrange
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: Self.directChatResponse(direct, of: account.userId, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        let field = open.window.searchField

        // Act
        Self.type("@bob:fabric.test", into: field)
        await field.settled()
        let bob = Self.messageRow(in: field.content)
        Self.type("@carol:fabric.test", into: field)
        await field.settled()
        let withCarol = Self.messageRow(in: field.content)
        await open.close()

        // Assert
        #expect(bob == nil)
        #expect(withCarol == carol)
    }

    /// A `/sync` answer that lists `room` in `m.direct` as `own`'s direct conversation with `user`, the two of them its
    /// only members.
    static func directChatResponse(_ room: RoomId, of own: UserId, with user: UserId) -> String {
        let create =
            #"{"event_id":"$direct-create:fabric.test","type":"m.room.create","state_key":"","sender":"\#(own.rawValue)","origin_server_ts":1700000500000,"content":{"creator":"\#(own.rawValue)","room_version":"10"}}"#
        let me =
            #"{"event_id":"$direct-me:fabric.test","type":"m.room.member","state_key":"\#(own.rawValue)","sender":"\#(own.rawValue)","origin_server_ts":1700000500001,"content":{"membership":"join"}}"#
        let other =
            #"{"event_id":"$direct-other:fabric.test","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000500002,"content":{"membership":"join"}}"#
        let direct = #"{"type":"m.direct","content":{"\#(user.rawValue)":["\#(room.rawValue)"]}}"#
        return #"{"next_batch":"s1","account_data":{"events":[\#(direct)]},"rooms":{"join":{"\#(room.rawValue)":{"state":{"events":[\#(create),\#(me),\#(other)]},"timeline":{"events":[],"limited":false}}}}}"#
    }

    /// Types `text` into the field as the field editor reports a change.
    static func type(_ text: String, into field: SearchFieldController) {
        field.field.stringValue = text
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
    }

    /// The person "Message @user:server" offers, if the panel shows that row.
    static func messageRow(in content: SearchSuggestionsContent) -> UserId? {
        guard case .typing(let rows) = content else {
            return nil
        }
        for row in rows {
            if case .messagePerson(let user) = row {
                return user
            }
        }
        return nil
    }

    /// Scrolls the timeline so an event row near the middle of its rows is at the middle of the visible rows, and
    /// returns that event.
    static func scrollToMiddle(of window: MainWindowController) throws -> EventId {
        let rows = window.timeline.displayed
        let table = window.timeline.table
        let clip = try #require(table.enclosingScrollView?.contentView)
        let index = try #require((rows.count / 2..<rows.count).first { if case .item(.event(_)) = rows[$0].id { true } else { false } })
        guard case .item(.event(let event)) = rows[index].id else {
            throw SearchWindowTestError.noEvent
        }
        let rect = table.rect(ofRow: index)
        clip.scroll(to: NSPoint(x: 0, y: rect.midY - clip.bounds.height / 2))
        table.enclosingScrollView?.reflectScrolledClipView(clip)
        return event
    }

    /// The row at the middle of the timeline's visible rows.
    static func middleRow(of window: MainWindowController) -> TimelineRowID? {
        let table = window.timeline.table
        guard let clip = table.enclosingScrollView?.contentView else {
            return nil
        }
        let visible = clip.documentVisibleRect
        let row = table.row(at: NSPoint(x: visible.midX, y: visible.midY))
        return window.timeline.displayed.indices.contains(row) ? window.timeline.displayed[row].id : nil
    }

    /// Resizes `window` and lays it out until the split view's items settle (the card follows at the next pass).
    static func resize(_ window: NSWindow, to size: NSSize) {
        window.setContentSize(size)
        for _ in 0..<3 {
            window.contentView?.needsLayout = true
            window.layoutIfNeeded()
        }
    }

    /// The results card's width for the content area now, with its leading inset.
    static func expectedWidth(of window: MainWindowController) -> CGFloat {
        let split = window.split
        let list = split.listItem.isCollapsed ? 0 : split.listItem.viewController.view.frame.width
        return SearchLayout.cardWidth(contentArea: split.splitView.bounds.width - list) + SearchResultsCardHost.leadingInset
    }

    /// Find in Conversation scopes the field to the shown conversation: Return on the query row searches that
    /// conversation only, and the scope control offers it as its second segment.
    @Test func findInConversationSearchesTheShownConversationOnly() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)

        // Act
        open.window.findInConversation()
        let placeholder = open.window.searchField.field.placeholderAttributedString?.string
        open.window.searchField.field.stringValue = "message"
        open.window.searchField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: open.window.searchField.field))
        await open.scene.settled { open.window.searchField.act(on: 0) }
        await open.scene.settle { search.results.content?.cards.isEmpty == false }
        let rooms = Set(search.results.content?.cards.map(\.hit.room) ?? [])
        let segments = search.results.header.scope.segmentCount
        let selected = search.results.header.scope.selectedSegment
        await open.close()

        // Assert
        #expect(placeholder == "Search in \u{2068}\u{FFFC}Room 0\u{2069}")
        #expect(rooms == [open.rooms[0]])
        #expect(segments == 2)
        #expect(selected == 1)
    }
}

/// Why a search window test could not arrange its scene.
enum SearchWindowTestError: Error {
    /// The timeline shows no event row.
    case noEvent
}
