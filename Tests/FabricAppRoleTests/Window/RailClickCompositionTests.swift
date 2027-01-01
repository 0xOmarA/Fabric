import AppKit
import FabricAPI
import FabricAccount
import FabricComponents
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The rail's items clicked where a mouse lands, in the production window (DESIGN.md 3.5.1, 3.5.6): the window's hit
/// test from each item's word, gap and ends must reach the item, so an item that a click never reaches fails here.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RailClickCompositionTests {
    @Test(arguments: ["Sent", "Threads", "Directories"])
    func oneStepBackFromDMsReturnsToThePageThatWasVisible(_ page: String) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        let (home, direct) = (open.rooms[0], open.rooms[1])
        try await open.showRoomWithRows(direct)
        await open.scene.settle { controller.pane.composer?.draftRestored == true }
        let draft = try #require(controller.pane.composer?.textView)
        draft.insertText("Check the quote", replacementRange: draft.selectedRange())
        try await open.showRoomWithRows(home)
        try #require(shell.shortcuts.perform("navigation.switcher"))
        await SearchPanelWindowTests.typeWithoutRefocusing(page, open, controller.searchField)
        controller.searchField.driver.confirm()
        await open.commandsSettled()
        let link = try #require(controller.visiblePagePlace?.link)
        let before = controller.history.entries.count
        let question = SceneMessage.text("$table:fabric.test", in: direct, body: "Which table?", at: 1_700_000_405_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [question])
        controller.chooseRailTab(.directMessages)
        await open.scene.settle { open.session.shownRoom == direct && open.session.list.scope == .directMessages }
        #expect(controller.roomBrowser == nil)
        #expect(controller.history.entries.count == before + 1)
        await open.scene.settle { controller.pane.composer?.draftRestored == true }
        let writing = page == "Threads"
        let writer = try #require(controller.pane.composer?.textView)
        try #require(writer.string.isEmpty)
        if writing {
            shell.makeFirstResponder(writer)
            writer.insertText("Can we meet?", replacementRange: writer.selectedRange())
            writer.setSelectedRange(NSRange(location: 4, length: 2))
        }
        controller.perform(.back)
        await open.commandsSettled()
        #expect(controller.visiblePagePlace?.link == link)
        if page == "Sent" { #expect(controller.draftsPage?.tab == .sent) }
        #expect(open.session.list.scope == .account)
        controller.perform(.forward)
        await open.commandsSettled()
        #expect(open.session.listView.tab == .directMessages)
        await open.scene.settle { open.session.list.scope == .directMessages }
        #expect(open.session.shownRoom == direct && open.session.list.scope == .directMessages)
        let resumed = try #require(controller.pane.composer?.textView)
        #expect(resumed.string == (writing ? "Can we meet?" : ""))
        #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("Check the quote"))
        if writing {
            #expect(resumed.selectedRange() == NSRange(location: 4, length: 2))
            resumed.undoManager?.undo()
            #expect(resumed.string.isEmpty)
        }
        await open.close()
    }

    @Test(arguments: [RailTab.directMessages, .mentions])
    func openingDraftsByNameShowsHomeAndBackRestoresThePreviousView(_ origin: RailTab) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settled { controller.chooseRailTab(origin) }
        if origin == .directMessages { await open.scene.settle { open.session.shownRoom == open.rooms[1] } }
        try #require(window.shortcuts.perform("navigation.switcher"))
        await SearchPanelWindowTests.typeWithoutRefocusing("Drafts", open, controller.searchField)
        controller.searchField.driver.confirm()
        await open.commandsSettled()
        #expect(controller.draftsPage?.tab == .drafts && open.session.list.currentLink == .draftsAndSent)
        #expect(open.session.listView.tab == .home && open.session.list.scope == .account)
        controller.perform(.back)
        await open.commandsSettled()
        #expect(open.session.listView.tab == origin)
        if origin == .directMessages { #expect(open.session.shownRoom == open.rooms[1]) }
        await open.close()
    }

    @Test func aNewMessageWhileInDMsReturnsWithItsHomeSidebarAndEditor() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let (home, direct) = (open.rooms[0], open.rooms[1])
        let controller = open.window
        let window = try #require(controller.window)
        try await open.showRoomWithRows(home)
        await open.scene.settled { controller.perform(.directMessages) }
        await open.scene.settle { open.session.shownRoom == direct && controller.pane.composer?.draftRestored == true }
        let previous = try #require(controller.pane.composer?.textView)
        window.makeFirstResponder(previous)
        await open.session.listModel.prepareFilter(.all)
        let question = SceneMessage.text("$print:fabric.test", in: home, body: "Can the cover wait?", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [question])
        controller.perform(.home)
        #expect(open.session.list.scope == .directMessages || open.session.shownRoom == home)
        window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
        await open.commandsSettled()
        #expect(open.session.list.scope == .account && open.session.shownRoom == home)
        #expect(previous.string.isEmpty)
        #expect(controller.pane.composer?.textView.string == "y")
        #expect(window.firstResponder === controller.pane.composer?.textView)
        await open.close()
    }

    @Test(arguments: [RailTab.home, .directMessages], [false, true])
    func returningToAListCannotTakeBackTheSwitcher(_ tab: RailTab, replying: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let host = try #require(controller.window as? ShellWindow)
        let previous = open.rooms[tab == .home ? 0 : 1]
        try await open.showRoomWithRows(open.rooms[0])
        if tab == .directMessages { controller.chooseRailTab(.directMessages) }
        await open.scene.settle { open.session.shownRoom == previous && controller.pane.composer?.draftRestored == true }
        if replying {
            let parent = try #require(controller.timeline.model?.key)
            let root = try EventId(tab == .home ? "$m0-1:fabric.test" : "$m1-1:fabric.test")
            controller.openThread(root, in: parent)
            await open.scene.settle { controller.threadCard.composer?.draftRestored == true }
        }
        let writer = try #require((replying ? controller.threadCard.composer : controller.pane.composer)?.textView)
        try #require(host.makeFirstResponder(writer))
        writer.insertText("Leave this here", replacementRange: writer.selectedRange())
        controller.chooseRailTab(tab == .home ? .directMessages : .home)
        await open.scene.settle { open.session.shownRoom != previous && controller.pane.composer?.draftRestored == true }
        let news = SceneMessage.text("$news:fabric.test", in: open.rooms[2], body: "Any news?", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [news])
        controller.chooseRailTab(tab)
        host.sendEvent(try ComposerFocusRealWindowTests.key("k", host, modifiers: .command, code: 40))
        try #require(controller.searchField.focused)
        let input = try #require(host.firstResponder as? NSTextView)
        input.insertText("Room ", replacementRange: input.selectedRange())
        func scopes() -> [RoomId] {
            controller.searchField.driver.panel.content.rows.compactMap {
                if case .queryIn(_, let target) = $0 { return target.conversation.conversation.room }
                return nil
            }
        }
        #expect(scopes() == [previous])
        await open.commandsSettled()
        await controller.searchField.settled()
        #expect(scopes() == [previous])
        host.sendEvent(try ComposerFocusRealWindowTests.key("2", host, code: 19))
        await controller.searchField.settled()
        #expect(controller.searchField.field.stringValue == "Room 2")
        #expect(host.firstResponder === input)
        let restored = try #require((replying ? controller.threadCard.composer : controller.pane.composer)?.textView)
        #expect(restored.string == "Leave this here")
        if replying && tab == .directMessages {
            await SearchPanelWindowTests.key(#selector(NSResponder.cancelOperation(_:)), open, controller.searchField)
            #expect(host.firstResponder === restored)
        } else {
            host.sendEvent(try ComposerFocusRealWindowTests.key("\r", host, code: 36))
            await open.commandsSettled()
            #expect(open.session.shownRoom == open.rooms[2])
        }
        for room in open.rooms {
            #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
        }
        await open.close()
    }

    @Test(arguments: [true, false])
    func returningToHomeOnlySeparatesADraftForANewMessageHere(sameRoom: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let (home, direct) = (open.rooms[0], open.rooms[1])
        let controller = open.window
        let host = try #require(controller.window)
        try await open.showRoomWithRows(home)
        let writer = try #require(controller.pane.composer?.textView)
        writer.insertText("Start at ", replacementRange: writer.selectedRange())
        controller.perform(.directMessages)
        await open.scene.settle { open.session.shownRoom == direct && controller.pane.composer?.draftRestored == true }
        let question = SceneMessage.text("$chairs:fabric.test", in: sameRoom ? home : open.rooms[2], body: "Any chairs?", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [question])
        controller.perform(.home)
        host.sendEvent(try ComposerFocusRealWindowTests.key("9", host, code: 25))
        await open.commandsSettled()
        #expect(open.session.shownRoom == home)
        #expect(controller.pane.composer?.textView.string == (sameRoom ? "9" : "Start at 9"))
        #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("Start at") == sameRoom)
        await open.close()
    }

    @Test(arguments: [false, true])
    func closingADirectMessageReturnsToItsRowWithoutOpeningAnother(revisit: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let window = try #require(controller.window)
        try await open.showRoomWithRows(open.rooms[1])
        await open.scene.settled { controller.chooseRailTab(.directMessages) }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] && open.session.list.scope == .directMessages }
        let editor = try #require(controller.pane.composer?.textView)
        try #require(window.makeFirstResponder(editor))
        let close = try #require(ConversationMenuTests.key(".", .command, in: window))
        #expect(window.performKeyEquivalent(with: close))
        let list = open.session.list
        let cursor = list.room(atRow: list.table.selectedRow)
        let focused = window.firstResponder === list.table
        #expect(open.session.shownRoom == nil && focused && cursor == open.rooms[0])
        if revisit {
            await open.scene.settled { controller.chooseRailTab(.home) }
            await open.scene.settle { open.session.shownRoom == open.rooms[1] }
            let home = try #require(controller.pane.composer?.textView)
            try #require(window.makeFirstResponder(home))
            let question = SceneMessage.text("$newquestion", in: open.rooms[0], body: "Which poster?", at: 1_700_000_400_000)
            try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [question])
            controller.chooseRailTab(.directMessages)
        }
        window.sendEvent(try ComposerFocusRealWindowTests.key("r", window, code: 15))
        await open.scene.settle { list.scope == .directMessages && list.findField.stringValue == "r" }
        #expect(open.session.shownRoom == nil && window.firstResponder === list.findField.currentEditor())
        await open.close()
    }

    @Test(arguments: [RailTab.home, .directMessages], [true, false])
    func returningToAConversationWithAThreadKeepsTheIntendedWriter(tab: RailTab, replying: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let window = try #require(controller.window)
        let index = tab == .home ? 0 : 1
        let parent = TimelineKey(account: open.account.key, room: open.rooms[index], thread: .main)
        let root = try EventId("$m\(index)-1:fabric.test")
        try await open.showRoomWithRows(open.rooms[0])
        if tab == .directMessages { controller.chooseRailTab(.directMessages) }
        await open.scene.settle { controller.timeline.model?.key == parent && controller.pane.composer?.draftRestored == true }
        controller.openThread(root, in: parent)
        await open.scene.settle { controller.threadCard.composer?.draftRestored == true }
        let field = try #require((replying ? controller.threadCard.composer : controller.pane.composer)?.textView)
        try #require(window.makeFirstResponder(field))
        field.insertText("ct", replacementRange: field.selectedRange())
        field.setSelectedRange(NSRange(location: 1, length: 0))
        controller.chooseRailTab(tab == .home ? .directMessages : .home)
        await open.scene.settle { open.session.shownRoom == open.rooms[1 - index] && controller.pane.composer?.draftRestored == true }
        let other = try #require(controller.pane.composer?.textView)
        try #require(window.makeFirstResponder(other))
        controller.chooseRailTab(tab)
        window.sendEvent(try ComposerFocusRealWindowTests.key("a", window, code: 0))
        await open.commandsSettled()
        let reply = controller.threadCard.composer
        #expect(reply?.draftKey == TimelineKey(account: parent.account, room: parent.room, thread: .thread(root: root)))
        #expect(reply?.textView.string == (replying ? "cat" : ""))
        #expect(controller.pane.composer?.draftKey == parent)
        #expect(controller.pane.composer?.textView.string == (replying ? "" : "cat"))
        #expect(other.string.isEmpty)
        await open.close()
    }

    /// Home and DMs each retain a visit. A paused sentence stays under the
    /// caret, but a note above an empty reply must never join the next message.
    @Test(arguments: [RailTab.home, .directMessages], [true, false])
    func railReturnsToWhatWasInTheField(tab: RailTab, writing: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        let (home, direct) = (open.rooms[0], open.rooms[1])
        let (controller, room) = (open.window, tab == .home ? home : direct)
        let window = try #require(controller.window)
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        if !writing {
            let keeper = try #require(controller.draftKeeper)
            try await keeper.save(RichDocument(blocks: [.paragraph([.text("For earlier")])]), for: key)
        }
        try await open.showRoomWithRows(home)
        if tab == .directMessages { controller.chooseRailTab(.directMessages) }
        await open.scene.settle { open.session.shownRoom == room && controller.pane.composer?.draftRestored == true }
        let writer = try #require(controller.pane.composer)
        if writing {
            writer.textView.insertText("ct", replacementRange: writer.textView.selectedRange())
            writer.textView.setSelectedRange(NSRange(location: 1, length: 0))
        } else {
            writer.prepareForReply()
            try #require(writer.keepsDraftAside)
        }
        controller.chooseRailTab(tab == .home ? .directMessages : .home)
        await open.scene.settle {
            open.session.shownRoom == (tab == .home ? direct : home) && controller.pane.composer?.draftRestored == true
        }
        let other = try #require(controller.pane.composer?.textView)
        try #require(window.makeFirstResponder(other))
        controller.chooseRailTab(tab)
        window.sendEvent(try ComposerFocusRealWindowTests.key("a", window, code: 0))
        await open.commandsSettled()
        let returned = try #require(controller.pane.composer)
        #expect(returned.draftKey == key && returned.textView.string == (writing ? "cat" : "a"))
        if !writing { #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("For earlier")) }
        #expect(other.string.isEmpty)
        await open.close()
    }

    @Test(arguments: [true, false])
    func returningToDMsBeforeTheListRefreshesKeepsTypingOutOfHome(visited: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        let controller = open.window
        let window = try #require(controller.window)
        let direct = open.rooms[0]
        try await open.showRoomWithRows(open.rooms[1])
        if visited {
            await open.scene.settled { controller.chooseRailTab(.directMessages) }
            await open.scene.settle { open.session.shownRoom == direct }
            await open.scene.settled { controller.chooseRailTab(.home) }
        }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && controller.pane.composer?.draftRestored == true }
        let home = try #require(controller.pane.composer?.textView)
        window.makeFirstResponder(home)
        home.insertText("For tomorrow", replacementRange: home.selectedRange())
        await open.session.listModel.prepareFilter(.people)
        let message = SceneMessage.text("$meet:fabric.test", in: direct, body: "Can you collect them?", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [message])
        controller.chooseRailTab(.directMessages)
        window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        window.sendEvent(try ComposerFocusRealWindowTests.key("e", window, code: 14))
        await open.scene.settle { open.session.shownRoom == direct && controller.pane.composer?.draftRestored == true }
        #expect(home.string == "For tomorrow")
        #expect(controller.pane.composer?.textView.string == "ye")
        await open.close()
    }

    @Test(arguments: [true, false])
    func backToTheDMListAndForwardToAChannelRestoreTheirOwnSidebars(usingSwitcher: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room2:fabric.test"]}"#, in: account.key)
        }
        let (session, window) = (open.session, open.window)
        let (channel, direct) = (open.rooms[1], open.rooms[2])
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settled { window.chooseRailTab(.directMessages) }
        await open.scene.settle { session.shownRoom == direct && session.list.scope == .directMessages }
        if usingSwitcher {
            let jump = SearchConversation(
                room: channel, name: "Room 1", mark: .privateRoom, line: .members(3), membership: .joined, encrypted: false)
            window.searchField.onOpenConversation(jump, "Can someone print the tags?", false)
        } else {
            window.perform(.newMessage)
            let editor = try #require(window.newMessage?.pane)
            await open.scene.settle { !editor.picker.loadingRooms }
            editor.onRequest?(.room(channel))
        }
        await open.scene.settle { session.shownRoom == channel && window.newMessage == nil && session.list.scope == .account }
        if usingSwitcher {
            await open.scene.settle { window.pane.composer?.draftRestored == true }
            #expect(session.list.selectedRoom == channel)
            #expect(window.pane.composer?.textView.string == "Can someone print the tags?")
        }
        let stops = window.history.entries.count
        for _ in 0..<2 {
            window.perform(.back)
            // The DM must already have the wider sidebar on its first draw.
            await open.scene.settle { session.shownRoom == direct }
            #expect(session.shownRoom == direct && session.list.selectedRoom == direct)
            #expect(session.list.scope == .directMessages && session.listView.tab == .directMessages)
            window.perform(.forward)
            await open.scene.settle { session.shownRoom == channel && session.list.scope == .account }
            #expect(session.shownRoom == channel && session.list.selectedRoom == channel)
            #expect(session.list.scope == .account && session.listView.tab == .home)
        }
        window.perform(.back)
        window.perform(.forward)
        await open.commandsSettled()
        #expect(session.list.scope == .account && session.list.selectedRoom == channel)
        #expect(window.history.current?.room == channel && session.shownRoom == channel)
        #expect(session.listView.tab == .home)
        #expect(window.history.entries.count == stops)
        await open.close()
    }

    /// Browsing in a one-column window must not take the user into the first
    /// unread DM or put the next keystroke in that conversation.
    @Test func narrowWindowWaitsForTheChosenDirectMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 2, unreadIn: [1, 2]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test","!room2:fabric.test"]}"#, in: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 540, height: 615))
        let frame = window.frame
        try #require(open.window.split.listItem.isCollapsed)
        await open.scene.settled { open.window.chooseRailTab(.directMessages) }
        let peek = open.window.railPeek
        let list = try #require(peek.popover?.content as? RoomListViewController)
        await open.scene.settle { list.displayed.count == 2 }
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(open.window.pane.composer?.model.room == open.rooms[0])
        #expect(peek.popover?.panel?.firstResponder === list.table)
        peek.popover?.panel?.cancelOperation(nil)
        #expect(!peek.isShown)
        #expect(open.session.shownRoom == open.rooms[0])

        await open.scene.settled { open.window.chooseRailTab(.directMessages) }
        let reopened = try #require(peek.popover?.content as? RoomListViewController)
        await open.scene.settle { reopened.displayed.count == 2 }
        let chosen = try #require(reopened.displayed.last?.id)
        let index = try #require(reopened.row(of: chosen))
        await open.scene.settled {
            reopened.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            #expect(reopened.openUnderCursor())
        }
        await open.scene.settle { open.session.shownRoom == chosen && open.session.list.scope == .directMessages }
        #expect(open.window.pane.composer?.model.room == chosen)
        #expect(!peek.isShown)
        #expect(window.frame == frame)
        await open.close()
    }

    @Test func compactSpaceShowsOnlyItsConversationsUntilOneIsChosen() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 1, space: "Work", spaceChildren: [0, 1])
        let window = try #require(open.window.window)
        let space = try RoomId("!space:fabric.test")
        let session = open.session
        try await open.showRoomWithRows(open.rooms[2])
        await open.scene.settle { session.rail.displayed.contains { $0.id == space } }
        SearchWindowTests.resize(window, to: ShellWindow.minimumSize)
        await open.scene.settled { session.rail.click(space) }
        let peek = open.window.railPeek
        let list = try #require(peek.popover?.content as? RoomListViewController)
        await open.scene.settle { list.displayed.count == 2 }
        #expect(Set(list.displayed.map(\.id)) == Set(open.rooms.prefix(2)))
        #expect(session.shownRoom == open.rooms[2])
        let room = try #require(list.displayed.last?.id)
        let row = try #require(list.row(of: room))
        await open.scene.settled {
            list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            #expect(list.openUnderCursor())
        }
        await open.scene.settle { session.shownRoom == room && session.listModel.filter == .space(space) }
        #expect(!peek.isShown)
        await open.scene.settled { session.rail.click(space) }
        #expect(peek.isBrowsing)
        SearchWindowTests.resize(window, to: NSSize(width: 1000, height: 700))
        #expect(!peek.isShown)
        #expect(session.list.selectedRoom == room)
        await open.close()
    }

    @Test func markingACompactSpaceReadLeavesOtherRoomsUnread() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, unreadIn: [0, 1], space: "Desk", spaceChildren: [0])
        let window = try #require(open.window.window)
        let space = try RoomId("!space:fabric.test")
        let session = open.session
        await open.scene.settle { session.rail.displayed.contains { $0.id == space } }
        func unread(_ id: RoomId) -> Bool {
            session.listModel.content.items.contains { $0.id == id && $0.badge != .none && $0.badge != .notCounted }
        }
        await open.scene.settle { unread(open.rooms[0]) && unread(open.rooms[1]) }
        SearchWindowTests.resize(window, to: ShellWindow.minimumSize)
        await open.scene.settled { session.rail.click(space) }
        let list = try #require(open.window.railPeek.popover?.content as? RoomListViewController)
        await open.scene.settle { list.displayed.map(\.id) == [open.rooms[0]] }
        let header = try #require(list.rows.first { $0.id == .header(.rooms) })
        let menu = try #require(list.rowMenu(header))
        let mark = try #require(menu.items.firstIndex { $0.title == L10n.cardMarkAllAsRead() })
        await open.scene.settled { menu.performActionForItem(at: mark) }
        await open.scene.settle { !unread(open.rooms[0]) }
        #expect(unread(open.rooms[1]))
        await open.close()
    }

    /// With a room row focused, Activity covers the list. AppKit's next keyboard
    /// stop can be Search, and the query panel must stay closed in both directions.
    @Test func activityFromTheRoomListGivesFocusDirectlyToTheFeed() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let list = open.session.list.table
        try #require(window.makeFirstResponder(list))
        window.autorecalculatesKeyViewLoop = false
        KeyViewLoop.link([list, open.window.searchField.field], replacing: [])
        let observation = Self.watchForSearch(in: window, controller: open.window)

        await open.scene.settled { open.window.chooseRailTab(.mentions) }
        observation.invalidate()
        let feed = try #require(open.window.activityInbox)
        let focused = (window.firstResponder as? NSView)?.isDescendant(of: feed.view)
        await open.close()

        #expect(focused == true)
    }

    /// Catch even temporary focus while AppKit is hiding the outgoing view.
    private static func watchForSearch(in window: NSWindow, controller: MainWindowController) -> NSKeyValueObservation {
        let field = ObjectIdentifier(controller.searchField.field)
        let editor = ObjectIdentifier(controller.searchField.field.editor)
        return window.observe(\.firstResponder, options: [.new]) { window, _ in
            MainActor.assumeIsolated {
                if let responder = window.firstResponder, [field, editor].contains(ObjectIdentifier(responder)) {
                    Issue.record("Search received focus while switching tabs")
                }
            }
        }
    }

    /// The toolbar is next in AppKit's key loop. Passing through it when dismissing the
    /// full-width feed creates the entire search panel and immediately throws it away.
    @Test func homeFromActivitySkipsSearchAndRefocusesTheComposer() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        await open.scene.settled { open.window.chooseRailTab(.mentions) }
        let feed = try #require(open.window.activityInbox)
        let first = try #require(window.firstResponder as? NSView)
        let focused = first.isDescendant(of: feed.view)
        window.autorecalculatesKeyViewLoop = false
        KeyViewLoop.link([first, open.window.searchField.field], replacing: [])
        let observation = Self.watchForSearch(in: window, controller: open.window)

        await open.scene.settled { open.window.chooseRailTab(.home) }
        observation.invalidate()
        let composer = try #require(open.window.pane.composer)
        let returned = window.firstResponder === composer.textView
        await open.close()

        #expect(focused == true)
        #expect(returned)
    }

    /// Alternating between the same two conversations should not scan the same history
    /// on every visit. Take the baseline after the first trip has absorbed any
    /// commits from initial sync. Only one alternate is kept, and none survives lock.
    @Test func preparedTabsReuseOneOtherRoomAndClearOnLock() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 3)
        let (first, second, third) = (open.rooms[0], open.rooms[1], open.rooms[2])
        try await open.showRoomWithRows(first)
        let files = try #require(open.window.preparedTabs?.files)
        let threads = try #require(open.window.preparedTabs?.threads)
        await open.scene.settle { files.answers > 0 }
        await open.commandsSettled()
        try await open.showRoomWithRows(second)
        try await open.showRoomWithRows(first)
        await open.commandsSettled()
        let before = files.statistics.readsStarted

        for _ in 0..<3 {
            try await open.showRoomWithRows(second)
            try await open.showRoomWithRows(first)
        }
        let cameBack = open.window.preparedTabs
        let after = files.statistics.readsStarted
        try await open.showRoomWithRows(second)
        try await open.showRoomWithRows(third)
        try await open.showRoomWithRows(first)
        let replaced = open.window.preparedTabs?.files
        try await open.showRoomWithRows(second)
        open.window.applyLock(.locked)
        open.window.applyLock(.active)
        try await open.showRoomWithRows(first)
        let unlocked = open.window.preparedTabs?.files
        await open.close()

        #expect(cameBack?.files === files)
        #expect(cameBack?.threads === threads)
        #expect(before > 0)
        #expect(before == after)
        #expect(replaced != nil && replaced !== files)
        #expect(unlocked != nil && unlocked !== replaced)
    }

    /// An edit in the other room invalidates its prepared listing even when the
    /// room's title and unread count stay the same.
    @Test func theLastRoomsFilesPickUpAnEditWhileAway() async throws {
        let room = try RoomId("!room0:fabric.test")
        let original = try EventId("$proof:fabric.test")
        let proof = SceneMessage.ownText(original.rawValue, in: room, body: "Proof", at: 1_700_000_420_000)
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, extra: [proof])
        try await open.showRoomWithRows(room)
        let files = try #require(open.window.preparedTabs?.files)
        try await open.showRoomWithRows(open.rooms[1])
        let before = files.statistics
        let url = "https://example.org/summer"
        let edit = EditLifetimeCompositionTests.editResponse(of: original, in: room, body: url)

        open.scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: edit)
        await open.scene.settle {
            open.scene.transport.requests(.get, TimelineActionsTests.syncPath).contains { $0.query("since") == "s2" }
        }
        let whileAway = files.statistics
        let tasks = files.queryTasks
        try await open.showRoomWithRows(room)
        await open.scene.settle { files.content.links.first?.url.rawValue == url }
        let links = files.content.links.map(\.url.rawValue)
        await open.close()

        #expect(tasks == 0)
        #expect(whileAway.recordsDrained == before.recordsDrained)
        #expect(whileAway.readsStarted == before.readsStarted)
        #expect(links == [url])
    }

    /// Each tab's whole item is one target in the window (the owner's report 15, B-113): its word, the gap between
    /// icon and word, and the item's leading end beside the word all reach the tab's tile and hover it, for Home, DMs and
    /// Mentions alike (on develop df0911286f a click on the Home and Mentions words, and on any word's left end, did
    /// nothing, and the word gave no hover).
    @Test func everyTabsWordGapAndEndsAreItsTilesTarget() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let rail = open.window.shell.rail
        let window = try #require(open.window.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let labels = rail.subviews.compactMap { $0 as? NSTextField }

        var misses: [String] = []
        for (tab, tile) in zip(RailTab.allCases, rail.tabTiles) {
            let label = try #require(labels.first { $0.stringValue == tab.label })
            let gapY = (min(tile.frame.maxY, label.frame.maxY) + max(tile.frame.minY, label.frame.minY)) / 2
            let points = [
                ("word", CGPoint(x: label.frame.midX, y: label.frame.midY)),
                ("gap", CGPoint(x: tile.frame.midX, y: gapY)),
                ("leading end", CGPoint(x: rail.bounds.minX + 3, y: label.frame.midY)),
                ("trailing end", CGPoint(x: rail.bounds.maxX - 3, y: label.frame.midY)),
            ]
            for (name, point) in points {
                let inWindow = rail.convert(point, to: nil)
                let hit = window.contentView?.hitTest(inWindow)
                let reaches = hit.map { $0 === tile || $0.isDescendant(of: tile) } ?? false
                if !reaches || !tile.receivesClick(at: inWindow) {
                    misses.append("\(tab.label) \(name) at \(point): hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                }
            }
        }
        await open.close()

        #expect(misses.isEmpty, "\(misses)")
    }

    /// Clicks `view` where a mouse at its centre lands: the window's hit test from the view's centre must reach `view`
    /// (a tile covered, misplaced or outside the window fails here), then the button is pressed as a click presses it.
    /// Returns whether the hit test reached it. A mouse-down sent through `NSApp.sendEvent` or the window ends this test
    /// process with status 0 before the scene settles (seen 2026-11-13, not yet understood), so the press is the button's:
    /// its cell's highlight turned on by the setter (the press a real click's tile heard in the real window), its action
    /// sent as the tracking sends it on release, and the highlight turned off by the route AppKit's click tracking ends
    /// with (`highlight(_:withFrame:in:)`, past the setter), so a press the button never hears end stays on, as it did in
    /// the real window (row K13, 2026-11-17). `performClick` is not used: it sets and clears the highlight by routes of
    /// its own, which hid that fault.
    static func click(_ view: NSView, in window: NSWindow, scene: AppScene) async throws -> Bool {
        window.contentView?.layoutSubtreeIfNeeded()
        let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = window.contentView?.hitTest(centre)
        let reached = hit.map { $0 === view || $0.isDescendant(of: view) } ?? false
        guard reached, let button = view as? NSButton else {
            return false
        }
        await scene.settled {
            button.cell?.isHighlighted = true
            button.sendAction(button.action, to: button.target)
            button.cell?.highlight(false, withFrame: button.bounds, in: button)
        }
        return true
    }
}
