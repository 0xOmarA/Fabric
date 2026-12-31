import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// View › All Unreads over the production window (Slack's All unreads): the Home list's place shows a group for the
/// conversation with unread messages, its header first and its messages oldest first; Mark as read on the group reads the
/// conversation, which leaves the view; choosing Home ends the view. Every wait runs through the scene.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnreadsViewCompositionTests {
    @Test func escapingBeforeTheFirstUnreadArrivesRestoresTheSidebarAndWriter() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2, unreadIn: [1, 2])
        try await open.showRoomWithRows(open.rooms[0])
        let host = try #require(open.window.window)
        let field = try #require(open.window.pane.composer?.textView)
        let list = open.session.list
        try #require(host.makeFirstResponder(field))
        host.layoutIfNeeded()
        let point = list.table.convert(CGPoint(x: list.table.bounds.midX, y: list.table.bounds.minY + 15), to: nil)
        open.window.openAllUnreads()
        let incoming = try #require(open.window.unreadsList)
        #expect(host.firstResponder === incoming.table)
        #expect(list.view.isAccessibilityHidden())
        #expect(host.contentView?.hitTest(point)?.isDescendant(of: list.table) != true)
        host.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", host, modifiers: .function, code: 125))
        host.sendEvent(try ComposerFocusRealWindowTests.key("\r", host, code: 36))
        host.sendEvent(try ComposerFocusRealWindowTests.key("\u{1b}", host, code: 53))
        #expect(host.firstResponder === field)
        #expect(!list.view.isHidden && !list.view.isAccessibilityHidden())
        await open.commandsSettled()
        #expect(!list.view.isHidden && !list.view.isAccessibilityHidden())
        #expect(open.window.unreadsList == nil && open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test(arguments: [false, true])
    func returnCanOpenAnUnreadBeforeTheSidebarHasItsRows(moveFirst: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, unreadIn: [1])
        await open.openRoom(open.rooms[0])
        let host = try #require(open.window.window)
        let original = try #require(open.window.pane.composer?.textView)
        try #require(host.makeFirstResponder(original))
        original.insertText("Save this", replacementRange: original.selectedRange())
        open.window.openAllUnreads()
        if moveFirst { host.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", host, modifiers: .function, code: 125)) }
        host.sendEvent(try ComposerFocusRealWindowTests.key("\r", host, code: 36))
        host.sendEvent(try ComposerFocusRealWindowTests.key("h", host, code: 4))
        host.sendEvent(try ComposerFocusRealWindowTests.key("i", host, code: 34))
        host.sendEvent(try ComposerFocusRealWindowTests.key("\r", host, code: 36))
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[1])
        #expect(open.window.pane.composer?.textView.string == "hi")
        for room in open.rooms {
            #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
        }
        await open.openRoom(open.rooms[0])
        #expect(open.window.pane.composer?.textView.string == "Save this")
        await open.close()
    }

    @Test func theEmptyQueueCanBeDismissedOrLeftForAnotherConversation() async throws {
        let open = try await OpenWindow.launch(rooms: 2)
        await open.openRoom(open.rooms[0])
        await open.scene.settle { open.window.pane.composer?.draftRestored == true }
        let host = try #require(open.window.window)
        let field = try #require(open.window.pane.composer?.textView)
        try #require(host.makeFirstResponder(field))
        open.window.openAllUnreads()
        await open.scene.settle { open.window.unreadsList?.showsEmptyState == true }
        let list = try #require(open.window.unreadsList)
        #expect(host.firstResponder === list.keyboardTarget)
        host.sendEvent(try ComposerFocusRealWindowTests.key("\u{1b}", host, code: 53))
        #expect(open.window.unreadsList == nil && host.firstResponder === field)
        open.window.openAllUnreads()
        open.window.openPickedRoom(open.rooms[1], mark: .privateRoom, in: open.session)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        #expect(open.window.unreadsList == nil && !open.session.listView.showsUnreads)
        #expect(!open.session.list.view.isHidden)
        await open.close()
    }

    @Test func resizingUnreadsKeepsTheSameMessageAndRestoresItsLines() async throws {
        let short = SceneMessage.text("$coffee", in: Self.room, body: "Coffee?", at: 1_700_000_400_000)
        let long = SceneMessage.text("$tide", in: Self.room,
            body: "I agree, especially if the time changes. I’m trying to see if the wind turns before high tide or after.",
            at: 1_700_000_401_000)
        let open = try await OpenWindow.launch(rooms: 2, extra: [short, long])
        let window = try #require(open.window.window)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        SearchWindowTests.resize(window, to: NSSize(width: 975, height: 710))
        open.window.openAllUnreads()
        let list = try #require(open.window.unreadsList)
        await open.scene.settle { list.entries.count >= 3 }
        let first = try #require(list.entries.firstIndex { Self.isHeader($0, of: Self.room) }) + 1
        let second = first + 1
        let table = list.table
        table.selectRowIndexes(IndexSet(integer: second), byExtendingSelection: false)
        let initial = table.rect(ofRow: second).height
        #expect(table.rect(ofRow: first).height < initial)
        SearchWindowTests.resize(window, to: NSSize(width: 1450, height: 810))
        #expect(table.rect(ofRow: second).height < initial)
        SearchWindowTests.resize(window, to: NSSize(width: 975, height: 710))
        #expect(table.rect(ofRow: second).height == initial)
        #expect(table.selectedRow == second && open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test(arguments: [true, false])
    func movingDownImmediatelyInUnreadsSelectsTheSameMessageAsWaiting(leave: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2, unreadIn: [1, 2])
        try await open.showRoomWithRows(open.rooms[0])
        let host = try #require(open.window.window)
        open.window.openAllUnreads()
        let list = try #require(open.window.unreadsList)
        let down = try ComposerFocusRealWindowTests.key("\u{F701}", host, modifiers: .function, code: 125)
        host.sendEvent(down)
        if leave { _ = host.makeFirstResponder(open.window.pane.composer?.textView) }
        await open.scene.settle { list.firstUnread != nil }
        let first = try #require(list.firstUnread)
        #expect(list.table.selectedRow == (leave ? -1 : first))
        if !leave {
            let messages = list.entries.indices.filter { index in
                if case .message = list.entries[index] { true } else { false }
            }
            for row in messages.dropFirst() {
                host.sendEvent(down)
                #expect(list.table.selectedRow == row)
            }
        }
        #expect(open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test func discloseAnUnreadConversationThenReturnTheKeyboardToHome() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        controller.openAllUnreads()
        let list = try #require(controller.unreadsList)
        await open.scene.settle { list.firstUnread != nil }
        let first = try #require(list.firstUnread)
        let count = list.entries.count
        list.table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
        let room = try #require(list.selectedGroup)
        let left = try ComposerFocusRealWindowTests.key("\u{F702}", window, modifiers: .function, code: 123)
        let right = try ComposerFocusRealWindowTests.key("\u{F703}", window, modifiers: .function, code: 124)
        list.table.keyDown(with: left)
        await open.scene.settle { list.entries.count < count }
        #expect(list.table.selectedRow == first - 1 && list.selectedGroup == room)
        list.table.keyDown(with: left)
        #expect(list.model?.collapsed.contains(room) == true)
        list.table.keyDown(with: right)
        await open.scene.settle { list.entries.count == count }
        list.table.keyDown(with: right)
        #expect(list.table.selectedRow == first && open.session.shownRoom == nil)
        list.showRooms()
        #expect(window.firstResponder === open.session.list.table)
        await open.close()
    }

    @Test(arguments: [false, true])
    func returningFromUnreadsResumesEditingAtTheOriginalCaret(thread: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        let host = try #require(open.window.window)
        SearchWindowTests.resize(host, to: NSSize(width: 1320, height: 840))
        if thread { try await ThreadCardCompositionTests.openFromRepliesBar(open) }
        else { try await open.showRoomWithRows(open.rooms[0]) }
        let composer = try #require(thread ? open.window.threadCard.composer : open.window.pane.composer)
        await open.scene.settle { composer.draftRestored }
        let editor = composer.textView
        try #require(host.makeFirstResponder(editor))
        editor.insertText("FirstNext", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        open.window.openAllUnreads()
        try #require(open.window.unreadsList != nil)
        host.sendEvent(try ComposerFocusRealWindowTests.key("\u{1b}", host, code: 53))
        #expect(host.firstResponder === editor && open.window.unreadsList == nil)
        host.sendEvent(try ComposerFocusRealWindowTests.key("\r", host, modifiers: .shift, code: 36))
        host.sendEvent(try ComposerFocusRealWindowTests.key("a", host, code: 0))
        #expect(editor.string == "First\naNext")

        // The shortcut can also focus an already open list. Keep typing
        // without dismissing it, then leave the list from the back button.
        open.window.openAllUnreads()
        let list = try #require(open.window.unreadsList)
        try #require(host.makeFirstResponder(editor))
        let shortcut = try #require(ConversationMenuTests.key("a", [.command, .shift], in: host))
        try #require(host.performKeyEquivalent(with: shortcut))
        try #require(host.firstResponder === list.keyboardTarget)
        host.sendEvent(try ComposerFocusRealWindowTests.key("b", host, code: 11))
        #expect(host.firstResponder === editor && editor.string == "First\nabNext")
        list.showRooms()
        #expect(host.firstResponder === editor)
        if thread { #expect(open.window.pane.composer?.textView.string == "") }
        await open.close()
    }

    @Test func aGlanceAtUnreadsKeepsTheDMLayoutUntilOpeningARoom() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, unreadIn: [0]) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: DetailsActionsCompositionTests.namedDirectChat())
        }
        let window = open.window
        let host = try #require(window.window)
        SearchWindowTests.resize(host, to: NSSize(width: 1320, height: 840))
        await open.scene.settled { window.perform(.directMessages) }
        await open.scene.settle { open.session.shownRoom == DetailsActionsCompositionTests.direct }
        host.layoutIfNeeded()
        let editor = try #require(window.pane.composer?.textView)
        let frame = editor.convert(editor.bounds, to: nil)
        window.openAllUnreads()
        let list = try #require(window.unreadsList)
        await open.scene.settle { list.firstUnread != nil }
        host.layoutIfNeeded()
        #expect(editor.convert(editor.bounds, to: nil) == frame)
        list.showRooms()
        #expect(window.unreadsList == nil && open.session.listView.tab == .directMessages)
        #expect(open.session.shownRoom == DetailsActionsCompositionTests.direct && editor === window.pane.composer?.textView)
        window.openAllUnreads()
        let again = try #require(window.unreadsList)
        await open.scene.settle { again.firstUnread != nil }
        again.openFirst()
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        #expect(open.session.listView.tab == .home && window.unreadsList === again)
        await open.close()
    }

    @Test func browsingUnreadConversationsKeepsActivityUntilPickingAMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 3, unreadIn: [1, 2])
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[0])
        let window = open.window
        let host = try #require(window.window)
        SearchWindowTests.resize(host, to: NSSize(width: 1240, height: 780))
        await open.scene.settled { window.perform(.activityInbox) }
        let feed = try #require(window.activityInbox?.activityFeed)
        feed.onAction(.toggleUnreads)
        let link = { feed.subviews.compactMap { $0 as? NSButton }.first {
            !$0.isHidden && $0.title == L10n.activityInboxUnreadMany(count: 2)
        } }
        await open.scene.settle { link() != nil }
        host.layoutIfNeeded()
        let linkButton = try #require(link())
        #expect(linkButton.sendAction(linkButton.action, to: linkButton.target))
        let peek = window.railPeek
        let list = try #require(peek.popover?.content as? UnreadsListViewController)
        await open.scene.settle { list.firstUnread != nil }
        #expect(window.showsActivityFeedOnly && open.session.shownRoom == open.rooms[0])
        #expect(peek.popover?.panel?.firstResponder === list.table)
        peek.popover?.panel?.cancelOperation(nil)
        #expect(!peek.isShown && window.showsActivityFeedOnly && link() != nil)
        window.router.perform(.showAllUnreads, sender: nil)
        let again = try #require(peek.popover?.content as? UnreadsListViewController)
        await open.scene.settle { again.firstUnread != nil }
        let chosen = try #require(again.model?.content.displayed?.groups.first?.id)
        again.openFirst()
        #expect(window.showsActivityFeedOnly || open.session.shownRoom == chosen)
        await open.scene.settle { open.session.shownRoom == chosen }
        #expect(!peek.isShown && window.activityInbox == nil)
        await open.scene.settled { window.perform(.back) }
        #expect(window.activityInbox?.activityFeed === feed && window.showsActivityFeedOnly)
        await open.close()
    }

    @Test func theSwitcherTakesTheNextLetterStraightFromTheUnreadList() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let host = try #require(window.window)
        let editor = try #require(window.pane.composer?.textView)
        await open.scene.settled { window.perform(.activityInbox) }
        window.openAllUnreads()
        let panel = try #require(window.railPeek.popover?.panel)
        let reopen = try #require(ConversationMenuTests.key("a", [.command, .shift], in: panel))
        #expect(panel.performKeyEquivalent(with: reopen))
        #expect(window.railPeek.popover?.panel === panel)
        let jump = try #require(ConversationMenuTests.key("k", .command, in: panel))
        #expect(panel.performKeyEquivalent(with: jump))
        host.sendEvent(try #require(ConversationMenuTests.key("r", [], in: host)))
        #expect(!window.railPeek.isShown && window.searchField.field.stringValue == "r")
        #expect(editor.string.isEmpty && window.showsActivityFeedOnly)
        await open.close()
    }

    @Test func narrowUnreadsLetsTheReaderChooseWithoutMovingTheirWindow() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2, unreadIn: [1, 2])
        let window = open.window
        let host = try #require(window.window)
        SearchWindowTests.resize(host, to: ShellWindow.minimumSize)
        let original = host.frame
        window.router.perform(.showAllUnreads, sender: nil)
        let peek = window.railPeek
        let list = try #require(peek.popover?.content as? UnreadsListViewController)
        await open.scene.settle { list.firstUnread != nil }
        #expect(host.frame == original)
        #expect(peek.popover?.panel?.firstResponder === list.table)
        peek.popover?.panel?.cancelOperation(nil)
        #expect(!peek.isShown && open.session.shownRoom == nil)
        try await open.showRoomWithRows(open.rooms[0])
        window.router.perform(.showAllUnreads, sender: nil)
        let second = try #require(peek.popover?.content as? UnreadsListViewController)
        await open.scene.settle { second.firstUnread != nil }
        #expect(open.session.shownRoom == open.rooms[0])
        let chosen = try #require(second.model?.content.displayed?.groups.first?.id)
        second.openFirst()
        await open.scene.settle { open.session.shownRoom == chosen }
        #expect(!peek.isShown && host.frame == original)
        await open.close()
    }

    /// The sidebar can have the whole list ready while All unreads still
    /// needs another page. Reaching the end opens no conversation.
    @Test func theEmptyPaneAndAllUnreadsReachTheSameRooms() async throws {
        let count = 68
        let open = try await OpenWindow.launch(rooms: count, messages: 1)
        let window = open.window
        await open.scene.settle { window.pane.tabContent?.view is CatchUpView }
        let pane = try #require(window.pane.tabContent?.view as? CatchUpView)
        let title = pane.summary.stringValue
        #expect(title == L10n.emptyPaneUnreadMany(count: count))
        await open.scene.settle { open.session.list.displayed.count == count }

        window.router.perform(.showAllUnreads, sender: nil)
        let list = try #require(window.unreadsList)
        await open.scene.settle { !list.entries.isEmpty }
        let last = try #require(list.entries.indices.last)
        list.table.selectRowIndexes(IndexSet(integer: last), byExtendingSelection: false)
        list.table.scrollRowToVisible(last)
        let selected = list.selectedGroup
        await open.scene.settle { list.model?.content.displayed?.groups.count == count }
        #expect(Set(list.model?.content.displayed?.groups.map(\.id) ?? []) == Set(open.rooms))
        #expect(list.selectedGroup == selected && selected != nil)
        let host = try #require(window.window)
        let normal = host.frame.size
        SearchWindowTests.resize(host, to: ShellWindow.minimumSize)
        #expect(window.pane.tabContent === list && !list.view.isHiddenOrHasHiddenAncestor)
        window.openAllUnreads()
        #expect(!window.railPeek.isShown && host.firstResponder === list.table)
        SearchWindowTests.resize(host, to: normal)
        #expect(!window.railPeek.isShown)
        #expect(window.pane.tabContent === list && list.selectedGroup == selected)
        #expect(open.session.shownRoom == nil)
        await open.close()
    }

    /// The conversation with unread messages.
    static let room = try! RoomId("!room1:fabric.test")

    /// The view shows the conversation's group, Mark as read empties it and leaves the conversation read, and Home ends it.
    @Test func allUnreadsGroupsTheUnreadMessagesAndMarkAsReadClearsAGroup() async throws {
        let unread = (0..<3).map { index in
            SceneMessage.text("$u\(index):fabric.test", in: Self.room, body: "unread \(index)", at: 1_700_000_400_000 + Int64(index) * 1_000)
        }
        let open = try await OpenWindow.launch(rooms: 2, extra: unread)
        let window = open.window

        window.router.perform(.showAllUnreads, sender: nil)
        await open.scene.settle { window.unreadsList?.entries.contains { Self.isHeader($0, of: Self.room) } == true }
        let list = try #require(window.unreadsList)
        let lines = list.entries.compactMap(Self.line)
        let header = try #require(list.entries.firstIndex { Self.isHeader($0, of: Self.room) })
        let labels = (1...3).map { offset in
            let cell = list.table.view(atColumn: 0, row: header + offset, makeIfNecessary: true)
                ?? list.table.rowView(atRow: header + offset, makeIfNecessary: true)
            return TestViews.all(NSView.self, in: cell)
                .filter { $0.isAccessibilityElement() && $0.accessibilityRole() == .button }
                .compactMap { $0.accessibilityLabel() }
        }
        let host = try #require(window.window)
        host.makeFirstResponder(list.table)
        list.table.selectRowIndexes(IndexSet(integer: header), byExtendingSelection: false)
        list.markSelectedGroupRead()
        await open.scene.settle { window.unreadsList?.entries.contains { Self.isHeader($0, of: Self.room) } == false }
        let unreadAfter = try await Self.mainUnread(open)
        let stayedInList = host.firstResponder === list.keyboardTarget && window.searchField.driver.panel.isHidden
        window.router.perform(.showMessagesScope, sender: nil)
        await open.scene.settle { window.unreadsList == nil }
        let ended = window.unreadsList == nil && !open.session.listView.showsUnreads
        await open.close()

        #expect(Array(lines.drop { $0 != "room:\(Self.room.rawValue)" }.prefix(4)) == [
            "room:\(Self.room.rawValue)", "$u0:fabric.test", "$u1:fabric.test", "$u2:fabric.test",
        ])
        for (index, buttons) in labels.enumerated() {
            #expect(buttons.count == 1)
            #expect(buttons.first?.localizedCaseInsensitiveContains("alice") == true)
            #expect(buttons.first?.contains("unread \(index)") == true)
        }
        #expect(unreadAfter == .exact(0))
        #expect(stayedInList)
        #expect(ended)
    }

    static func isHeader(_ entry: UnreadsListViewController.Entry, of room: RoomId) -> Bool {
        if case .header(let group, _) = entry { group.id == room } else { false }
    }

    /// A line as text: `room:<id>` for a header, the event ID for a message.
    static func line(_ entry: UnreadsListViewController.Entry) -> String? {
        switch entry {
        case .header(let group, _): "room:\(group.id.rawValue)"
        case .message(let row): row.id.rawValue
        }
    }

    /// The conversation's stored main unread count.
    static func mainUnread(_ open: OpenWindow) async throws -> UnreadCount? {
        let room = Self.room
        return try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> UnreadCount? in
            guard case .counted(let counts) = try UnreadRead.counts(of: room, account: AppScene.me, in: snapshot) else {
                return nil
            }
            return counts.main.unread
        }
    }
}
