import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Testing

/// Search in the main window (DESIGN.md 3.6) through the production composition: ⌘F's focus, the results card beside
/// the chosen result's conversation, Find in Conversation's scope, and Escape restoring what search covered.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchWindowTests {
    @Test(arguments: [false, true])
    func returningFromTheSameThreadPreviewKeepsOnlyTheCurrentReply(send: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = open.window
        let card = window.threadCard
        let original = try #require(card.composer)
        let insert = NSRange(location: NSNotFound, length: 0)
        original.textView.insertText("The printer is ready", replacementRange: insert)
        let file = ComposerAttachment.file(try TestScratch.newFolder(named: "proof").appending(path: "paper.txt"))
        if !send { original.attach([file]) }
        let search = try #require(window.search)
        await open.scene.settled { search.search(for: "reply") }
        await open.scene.settle { !search.page.cards.isEmpty }
        await open.scene.settled { search.page.choose(ThreadCardCompositionTests.reply) }
        await open.scene.settle { open.session.shownThread == .thread(root: ThreadCardCompositionTests.root) }
        let preview = try #require(window.pane.composer)
        window.window?.makeFirstResponder(preview.textView)
        #expect(preview.textView.string == "The printer is ready")
        #expect(preview.textView.isDescendant(of: window.pane.composerSurface))
        if send {
            await ThreadCardCompositionTests.send(" for the second proof.", in: preview, open: open)
            let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: open.rooms[0]) {
                $0.content["body"] == "The printer is ready for the second proof."
            }
            #expect(ThreadComposerCompositionTests.relation(of: sent)?["rel_type"] == "m.thread")
            await open.scene.settle { preview.textView.string.isEmpty }
        } else {
            preview.textView.insertText(" tomorrow", replacementRange: insert)
            preview.textView.setSelectedRange(NSRange(location: 21, length: 8))
        }
        await open.scene.settled { window.perform(.back) }
        await open.scene.settle { !search.isOpen && open.session.shownThread == .main }
        let returned = try #require(card.composer)
        #expect(returned.textView.isDescendant(of: card.composerSurface))
        #expect(returned.textView.string == (send ? "" : "The printer is ready tomorrow"))
        #expect(returned.attachments == (send ? [] : [file]))
        if !send {
            #expect(returned.textView.selectedRange() == NSRange(location: 21, length: 8))
            returned.textView.undoManager?.undo()
            #expect(returned.textView.string == "The printer is ready")
        }
        #expect(window.pane.composer?.textView.string == "")
        await open.close()
    }

    @Test func cancellingSearchInANarrowWindowRestoresTheConversationWithoutMovingTheWindow() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window)
        let search = try #require(controller.search)
        Self.resize(window, to: NSSize(width: 1220, height: 747))
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { !search.page.cards.isEmpty }
        Self.resize(window, to: NSSize(width: 513, height: 747))
        let chosen = window.frame
        await open.scene.settled { controller.searchField.escape() }
        window.layoutIfNeeded()
        #expect(window.frame == chosen)
        #expect(controller.split.listItem.isCollapsed)

        // An explicit request for the sidebar still needs usable room names.
        controller.perform(.toggleSidebar)
        window.layoutIfNeeded()
        #expect(!controller.split.listItem.isCollapsed)
        #expect(controller.split.listItem.viewController.view.frame.width >= MainSplitViewController.listMinimum)
        #expect(controller.split.conversationItem.viewController.view.frame.width >= MainSplitViewController.contentMinimum)
        await open.close()
    }

    /// ⌘F makes the toolbar's field first responder inside the shortcut handler, so twenty keys posted in the same
    /// main-actor turn, with no wait, all reach the field in order.
    @Test func twentyFastKeysAfterCommandFAllReachTheSearchField() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = try #require(open.window.window)
        let keys = Array("abcdefghijklmnopqrst").map(String.init)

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

        #expect(typed == keys.joined())
    }

    /// A row's Room details › Search in room scopes the field to that room as ⌘F scopes it to the shown one, leaving the
    /// shown room in place; its Copy › Copy name puts the row's name on the window's pasteboard.
    @Test func aRowsSearchInRoomScopesTheFieldToItAndCopyNameCopiesItsName() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        let list = open.session.list
        await open.scene.settle { list.rows.contains { $0.item?.id == open.rooms[1] } }
        let entry = try #require(list.rows.first { $0.item?.id == open.rooms[1] })
        let menu = try #require(list.rowMenu(entry))
        let details = try #require(menu.items.first { $0.title == "Room details" }?.submenu)
        let copy = try #require(menu.items.first { $0.title == "Copy" }?.submenu)

        let search = try #require(details.items.firstIndex { $0.title == "Search in room" })
        details.performActionForItem(at: search)
        let scoped = open.window.searchField.field.stringValue
        let shown = open.session.shownRoom
        let name = try #require(copy.items.firstIndex { $0.title == "Copy name" })
        copy.performActionForItem(at: name)
        let copied = pasteboard.string(forType: .string)
        await open.scene.settled { open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main) }
        open.window.findInConversation()
        let byKey = open.window.searchField.field.stringValue
        await open.close()

        #expect(details.items.map(\.title) == ["View room details", "Search in room"])
        #expect(copy.items.map(\.title) == ["Copy name", "Copy link"])
        #expect(scoped.hasPrefix("in:") && scoped == byKey, "\(scoped) \(byKey)")
        #expect(shown == open.rooms[0])
        #expect(copied == "Room 1")
    }

    /// The window's account changes while the results card is open (the field scoped by Find in Conversation): the new
    /// account's session shows none of the old account's search. No conversation is shown again, so Back gains no
    /// entry; the field is empty, unscoped and names the account again; the old results are closed.
    @Test func switchingAccountsWithResultsOpenLeavesTheNewAccountAlone() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 2 }
        let other = try #require(search.page.cards.first { $0.result.record.room == open.rooms.last })
        await open.scene.settled { search.page.choose(other.result.record.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        open.window.findInConversation()
        let visits = open.window.history.entries.count
        let field = open.window.searchField

        await open.scene.settled { open.window.show(session: open.session) }
        let entries = open.window.history.entries.count
        let state = (field.field.stringValue, field.field.placeholderString)
        let replaced = open.window.search !== search
        let isOpen = search.isOpen
        await open.close()

        #expect(entries == visits)
        #expect(state.0 == "")
        #expect(state.1 == "Search \u{2068}fabric.test\u{2069}")
        #expect(replaced)
        #expect(!isOpen)
    }

    /// A filter chosen in results searches its named room even while a different room is shown beside it.
    @Test func theRoomFilterNamesTheConversationSearched() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let firstRoom = try #require(open.rooms.first)
        let otherRoom = try #require(open.rooms.last)
        await open.scene.settled { open.session.show(firstRoom, anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        let page = search.page
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { page.cards.count == open.rooms.count }
        let other = try #require(page.cards.first { $0.result.record.room == otherRoom })
        await open.scene.settled { page.choose(other.result.record.event) }
        await open.scene.settle { open.session.shownRoom == otherRoom }

        await open.scene.settled { page.model.set(.in, to: firstRoom.rawValue) }
        await open.scene.settle { page.cards.map(\.result.record.room) == [firstRoom] }
        let visibleQuery = open.window.searchField.field.stringValue
        let rawScope = page.model.text.values(of: .in)
        let results = page.cards.map(\.result.record.room)
        let beside = open.session.shownRoom
        await open.close()

        #expect(visibleQuery.contains("Room 0"))
        #expect(rawScope == [firstRoom.rawValue])
        #expect(results == [firstRoom])
        #expect(beside == otherRoom)
    }

    /// A thread reply found by search opens in its thread: choosing its card shows the thread beside the results (the
    /// thread card is closed while they are open), and Return opens it as a notification of it does, the conversation's
    /// main timeline with the thread card on the thread (3.8); `ThreadCardNavigationCompositionTests` pins the card's
    /// selection of the reply on that path.
    @Test func threadReplyResultOpensInItsThread() async throws {
        let open = try await ThreadCardCompositionTests.launch()
        let shell = try #require(open.window.window)
        Self.resize(shell, to: NSSize(width: 1320, height: 840))
        let room = open.rooms[0]
        let root = ThreadCardCompositionTests.root
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "reply") }
        await open.scene.settle { search.page.cards.count == 1 }
        let card = try #require(search.page.cards.first)

        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle { open.session.shownRoom == room }
        let chosen = open.session.shownThread
        shell.layoutIfNeeded()
        let clip = open.window.timeline.scrollView.contentView
        #expect(abs(clip.bounds.minY) < 1, "Short threads start at the question in both panes")
        await open.scene.settled { search.page.commitChosen() }
        let window = open.window
        await open.scene.settle {
            window.inspector.content == .thread(room, root: root) &&
                SearchNavigationTests.rowView(of: card.result.record.event, in: window.threadCard.timeline)?.textView.text != nil
        }
        let committed = (open.session.shownThread, window.inspector.content, window.split.isRightCardShown)
        let marked = SearchNavigationTests.rowView(of: card.result.record.event, in: window.threadCard.timeline)?.textView.matches
        let isOpen = search.isOpen
        await open.scene.settled { window.perform(.back) }
        #expect(search.isOpen && search.page.chosen == card.result.record.event)
        // A changed page may still be reading. Never expose the parent editor while it does.
        #expect(search.presenter.arrangement == .resultsOnly || open.session.shownThread == .thread(root: root))
        await open.commandsSettled()
        #expect(search.presenter.arrangement == .beside)
        #expect(open.session.shownThread == .thread(root: root))
        #expect(window.pane.composer?.draftKey?.thread == .thread(root: root))
        #expect(window.timeline.openThreadRoot == nil)
        #expect(shell.firstResponder === search.page.document)
        await open.scene.settled { window.perform(.forward) }
        await open.scene.settle { window.inspector.content == .thread(room, root: root) && !search.isOpen }
        await open.close()

        #expect(card.result.record.threadRoot == root)
        #expect(chosen == .thread(root: root))
        #expect(marked == ["reply"])
        #expect(committed.0 == .main)
        #expect(committed.1 == .thread(room, root: root))
        #expect(committed.2)
        #expect(!isOpen)
    }

    @Test func pressingTheReplyCountWritesToThatThreadAndBackRestoresTheResults() async throws {
        let room = try RoomId("!room0:fabric.test")
        let root = try EventId("$root:fabric.test")
        let reply = SceneMessage(
            room: room, id: "$reply:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"Ready","m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}"#,
            timestamp: 1_700_000_300_000)
        let open = try await OpenWindow.launch(
            rooms: 2, messages: 1, extra: [SceneMessage.text(root.rawValue, in: room, body: "alder print", at: 1_700_000_200_000), reply])
        try await open.showRoomWithRows(open.rooms[1])
        let search = try #require(open.window.search)
        let window = try #require(open.window.window)
        await open.scene.settled { search.search(for: "alder") }
        await open.scene.settle { search.page.cards.first?.drawsRow == true }
        window.layoutIfNeeded()
        let card = try #require(search.page.cards.first)
        let pills = try #require(card.subviews.compactMap { $0 as? SearchResultPillsView }.first)
        let count = try #require(pills.subviews.compactMap { $0 as? NSButton }.first)
        #expect(count.accessibilityLabel()?.contains("1 reply") == true)
        let middle = count.convert(CGPoint(x: count.bounds.midX, y: count.bounds.midY), to: nil)
        #expect(window.contentView?.hitTest(middle) === count)
        count.performClick(nil)
        window.sendEvent(try ComposerFocusRealWindowTests.key("x", window, code: 7))
        await open.scene.settle { open.window.threadCard.composer?.textView.string == "x" }
        let correct = open.window.inspector.content == .thread(room, root: root) && open.window.pane.composer?.textView.string == ""
        open.window.perform(.back)
        await open.scene.settle { search.isOpen }
        let restored = search.page.chosen == root && search.page.model.text.text == "alder"
        await open.close()
        #expect(correct && restored)
    }

    /// The results card's width beside a chosen result follows the content area after an account switch: half of it,
    /// clamped to 400 to 600 pt, as the window widens and as it narrows (leaving the conversation card its 400 pt). With
    /// the list pane given way to the results, the content area is the window less the rail, so half of it is within 400
    /// to 600 pt from 1100 to 1280 pt. When the person shows the list pane in a 1000 pt window, the list pane keeps its
    /// 200 pt and the results card and the conversation card cannot both keep 400 beside it, so the chosen conversation
    /// takes the results' place, as below 980 pt, and no pane is squeezed.
    @Test func resultsCardFollowsTheContentAreasWidth() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let controller = open.window
        let window = try #require(controller.window)
        await open.scene.settled { controller.show(session: open.session) }
        Self.resize(window, to: NSSize(width: 1440, height: 900))
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { !search.page.cards.isEmpty }
        let card = try #require(search.page.cards.first)
        await open.scene.settled { search.page.choose(card.result.record.event) }
        await open.scene.settle { search.presenter.chosen }
        Self.resize(window, to: NSSize(width: 1100, height: 900))
        let standard = (search.presenter.host.view.frame.width, Self.expectedWidth(of: controller))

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
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let controller = open.window
        let window = try #require(controller.window)
        Self.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        let field = controller.toolbar.band.searchField
        let before = (list: controller.split.listItem.viewController.view.frame.width, field: field.convert(field.bounds, to: nil).minX)

        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { !search.page.cards.isEmpty }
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
        await open.scene.settle { !search.page.cards.isEmpty }
        await open.scene.settled { controller.searchField.escape() }
        let hiddenByPerson = controller.split.listItem.isCollapsed
        await open.close()

        #expect(abs(before.list - MainSplitViewController.listWidth(forWindowWidth: window.frame.width)) < 1, "\(before)")
        #expect(during.hidden)
        #expect(during.cardLeading == FabricMetric.railWidth, "\(during)")
        #expect(during.field == before.field, "\(during) against \(before)")
        #expect(!after.hidden)
        #expect(after.list == before.list)
        #expect(hiddenByPerson)
    }

    /// The placeholder names the user once another signed-in account is on the same server, read from the registry's
    /// signed-in accounts (not the sessions opened so far), and again whenever the registry changes.
    @Test func searchPlaceholderNamesTheUserWhenAnotherSignedInAccountSharesTheServer() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.commandsSettled()
        let field = open.window.searchField.field
        let alone = field.placeholderString
        let registry = await open.window.signedInUsers()

        open.window.signedInUsers = { [AppScene.me, try! UserId("@noor:fabric.test")] }
        open.window.accountsChanged()
        await open.commandsSettled()
        let shared = field.placeholderString
        open.window.signedInUsers = { [AppScene.me, try! UserId("@noor:other.example")] }
        open.window.accountsChanged()
        await open.commandsSettled()
        let elsewhere = field.placeholderString
        await open.close()

        #expect(registry == [AppScene.me])
        #expect(alone == "Search \u{2068}fabric.test\u{2069}")
        #expect(shared == "Search \u{2068}@me:fabric.test\u{2069}")
        #expect(elsewhere == alone)
    }

    /// A guest is offered "Message @user:server" only for a person it has a direct conversation with: none for Bob,
    /// with whom it has none, and the row for Carol, whose direct conversation the account holds.
    @Test func messageRowIsOfferedToAGuestOnlyWithADirectConversation() async throws {
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: Self.directChatResponse(direct, of: account.userId, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        let field = open.window.searchField

        Self.type("@bob:fabric.test", into: field)
        await field.settled()
        let bob = Self.messageRow(in: field.driver.panel.content)
        Self.type("@carol:fabric.test", into: field)
        await field.settled()
        let withCarol = Self.messageRow(in: field.driver.panel.content)
        await open.close()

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
    static func messageRow(in content: SearchPanelContent) -> UserId? {
        for row in content.rows {
            if case .address(.message(let user)) = row {
                return user
            }
        }
        return nil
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

    /// The window's Find in Conversation command submits an in: query to the results page.
    @Test func findInConversationSearchesTheShownConversationOnly() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let room = try #require(open.rooms.first)
        let window = try #require(open.window.window)
        Self.resize(window, to: NSSize(width: 1290, height: 815))
        try await open.showRoomWithRows(room)
        await open.scene.settle { open.window.canPerform(.findInConversation) }
        let field = open.window.searchField
        let search = try #require(open.window.search)
        let page = search.page
        let original = try #require(open.window.timeline.model)
        let editor = try #require(open.window.pane.composer)

        await open.scene.settled {
            open.window.findInConversation()
            Self.type(field.field.stringValue + "message", into: field)
            field.driver.confirm()
        }
        await open.scene.settle { !page.cards.isEmpty }
        let rooms = Set(page.cards.map(\.result.record.room))
        #expect(rooms == [room])
        #expect(search.presenter.arrangement == .beside && !search.presenter.chosen)
        #expect(open.window.publisher.showsSearchPreview)
        let width = search.presenter.appliedWidth
        let match = try #require(page.cards.first?.result.record.event)
        let row = try #require(SearchNavigationTests.rowView(of: match, in: open.window.timeline))
        #expect(row.textView.matches == ["message"])
        #expect(open.window.timeline.searchJump == nil && row.jumpFlash == nil)
        await open.scene.settled { page.choose(match) }
        #expect(search.presenter.chosen && search.presenter.appliedWidth == width)
        #expect(open.window.timeline.model === original)
        #expect(open.window.timeline.searchJump?.event == match)
        await open.scene.settled { field.escape() }
        #expect(!search.isOpen && !open.window.publisher.showsSearchPreview)
        #expect(open.window.timeline.model === original && open.window.pane.composer === editor)
        #expect(open.window.timeline.searchJump == nil)
        #expect(SearchNavigationTests.rowView(of: match, in: open.window.timeline)?.textView.matches.isEmpty == true)
        await open.close()
    }

    @Test func messageSearchKeepsTheRoomUnlessNarrowOrScopedElsewhere() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = try #require(open.window.window)
        let search = try #require(open.window.search)
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        Self.resize(window, to: NSSize(width: 910, height: 815))
        await open.scene.settled { search.search(for: "in:\(room.rawValue) message") }
        #expect(search.presenter.arrangement == .resultsOnly)
        Self.resize(window, to: NSSize(width: 1290, height: 815))
        await open.scene.settle { search.presenter.arrangement == .beside }
        #expect(!search.presenter.chosen)
        let column = search.presenter.appliedWidth
        await open.scene.settled { search.page.model.clearFilters() }
        #expect(search.presenter.arrangement == .beside && search.presenter.appliedWidth == column)
        await open.scene.settled { search.search(for: "in:\(open.rooms[1].rawValue) message") }
        #expect(search.presenter.arrangement == .resultsOnly)
        await open.close()
    }
}
