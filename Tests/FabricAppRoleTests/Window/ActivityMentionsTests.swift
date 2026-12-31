import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Testing

@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityMentionsTests {
    private func inboxWithTwoMentions(
        fromHome: Bool = false, direct: Bool = false, changeRoom: Bool = false
    ) async throws -> (OpenWindow, NSTableView, [UserId]) {
        let other = try UserId("@design:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, messages: fromHome ? 3 : 0) { scene, account in
            if direct {
                try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
            }
            try await scene.name(AppScene.alice, "Alex", in: RoomId("!room0:fabric.test"), of: account.key)
            try await scene.name(other, "Alex", in: RoomId("!room1:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        if fromHome {
            try await open.showRoomWithRows(open.rooms[0])
            let draft = try #require(open.window.pane.composer)
            await open.scene.settle { draft.draftRestored }
            draft.textView.insertText("Monday", replacementRange: draft.textView.selectedRange())
            draft.keepDraftNow()
            if changeRoom { try await open.showRoomWithRows(open.rooms[1]) }
        }
        let names = [AppScene.alice, other]
        let alerts = names.enumerated().map { index, user in
            #"""
            {"actions":["notify",{"set_tweak":"highlight"}],"read":false,"room_id":"!room\#(index):fabric.test",
             "ts":1700000010000,"event":{"event_id":"$note\#(index):fabric.test","sender":"\#(user.rawValue)",
             "type":"m.room.message","origin_server_ts":1700000010000,
             "content":{"msgtype":"m.text","body":"Ready?","m.mentions":{"user_ids":["@me:fabric.test"]}}}}
            """#
        }
        open.scene.transport.answer(.get, "/_matrix/client/v3/notifications", status: 200,
                                    body: #"{"notifications":[\#(alerts.joined(separator: ","))]}"#)
        open.window.perform(.mentions)
        let inbox = try #require(open.window.activityInbox)
        let feed = inbox.activityFeed
        let older = { feed.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.title == L10n.activityInboxLoadOlderMentions() } }
        await open.scene.settle { older() != nil }
        older()?.performClick(nil)
        await open.scene.settle { (feed.keyboardTarget as? NSTableView)?.numberOfRows == 2 }
        let table = try #require(feed.keyboardTarget as? NSTableView)
        return (open, table, names)
    }

    @Test func readingOneUnreadKeepsItsRowBesideTheAnswerUntilTheDetailCloses() async throws {
        let (open, table, _) = try await inboxWithTwoMentions()
        let controller = open.window
        let inbox = try #require(controller.activityInbox)
        let feed = inbox.activityFeed
        for step in [TraversalStep.next, .previous] {
            let id = try #require(inbox.adjacentActivity(step, unreadOnly: false))
            feed.onAction(.mark(id, unread: true))
        }
        await open.scene.settled {}
        feed.onAction(.toggleUnreads)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: true) != nil }
        let first = try #require(inbox.adjacentActivity(.next, unreadOnly: true))
        inbox.stepActivity(.next, unreadOnly: true)
        await open.scene.settle { controller.activitySourceShown && inbox.opened == first }
        let next = try #require(inbox.adjacentActivity(.next, unreadOnly: true))
        feed.onAction(.mark(first, unread: false))
        await open.scene.settled {}
        #expect(table.numberOfRows == 2)
        #expect(inbox.adjacentActivity(.next, unreadOnly: true) == next)
        inbox.stepActivity(.next, unreadOnly: true)
        await open.scene.settle { inbox.opened == next }
        feed.onAction(.mark(next, unread: false))
        await open.scene.settled {}
        #expect(table.numberOfRows == 2 && table.selectedRow == 1)
        let window = try #require(controller.window)
        let close = try #require(ConversationMenuTests.key(".", .command, in: window))
        #expect(window.performKeyEquivalent(with: close))
        let returnedToFeed = controller.showsActivityFeedOnly
        #expect(returnedToFeed)
        await open.scene.settle { table.numberOfRows == 0 }
        #expect(inbox.opened == nil)
        await open.close()
    }

    @Test func matchingSendersInDifferentRoomsStillHaveDistinctActivityRows() async throws {
        let (open, table, names) = try await inboxWithTwoMentions()
        let labels = (0..<table.numberOfRows).compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: true)?.accessibilityLabel() }
        for user in names {
            #expect(labels.filter { $0.contains("Alex, " + user.rawValue) }.count == 1)
        }
        await open.close()
    }

    @Test func historyRestoresAFilteredFeedButOpeningActivityShowsTheFullView() async throws {
        let (open, table, _) = try await inboxWithTwoMentions(fromHome: true)
        let controller = open.window
        let feed = try #require(controller.activityInbox?.activityFeed)
        await open.scene.settled { feed.onAction(.search("missing phrase")) }
        await open.scene.settle { table.numberOfRows == 0 }
        await open.scene.settled { controller.perform(.back) }
        #expect(controller.activityInbox == nil)
        await open.scene.settled { controller.perform(.forward) }
        #expect(controller.activityInbox?.activityFeed === feed && table.numberOfRows == 0)
        await open.scene.settled { controller.perform(.back) }
        await open.scene.settled { controller.perform(.activityInbox) }
        await open.commandsSettled()
        #expect(controller.activityInbox?.selected == "mentions")
        #expect(table.numberOfRows == 2 && table.selectedRow == -1)
        #expect(controller.window?.firstResponder === table)
        await open.close()
    }

    @Test(arguments: [false, true])
    func openingDraftsFromActivityNeverUncoversTheConversationBehindIt(reverse: Bool) async throws {
        let (open, table, _) = try await inboxWithTwoMentions(fromHome: true)
        let controller = open.window
        // Row count updates before layout removes the empty state.
        controller.window?.layoutIfNeeded()
        try #require(!table.isHiddenOrHasHiddenAncestor)
        controller.presentDraftsPage()
        let page = try #require(controller.draftsPage)
        controller.window?.layoutIfNeeded()
        #expect(!table.isHiddenOrHasHiddenAncestor)
        if reverse { controller.perform(.activityInbox) }
        await open.commandsSettled()
        if reverse {
            #expect(controller.draftsPage == nil)
        } else {
            #expect(page.drafts.rows.count == 1 && page.view.isDescendant(of: controller.conversationCard.view))
            controller.perform(.back)
            await open.commandsSettled()
        }
        #expect(!table.isHiddenOrHasHiddenAncestor && table.numberOfRows == 2)
        #expect(!controller.conversationCard.view.isAccessibilityHidden())
        await open.close()
    }

    @Test func typingAsActivityOpensCannotClearOrSelectNotifications() async throws {
        let (open, table, _) = try await inboxWithTwoMentions()
        let window = try #require(open.window.window as? ShellWindow)
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let keys = try [("s", UInt16(1)), ("e", 14), ("e", 14), (" ", 49), ("u", 32)].map {
            try ComposerFocusRealWindowTests.key($0.0, window, code: $0.1)
        }
        try #require(window.makeFirstResponder(table))
        try #require(row.accessibilityPerformPress())
        for key in keys { window.sendEvent(key) }
        // The archived event may still need a remote read. Local typing need not wait for it.
        await open.scene.settle { open.window.pane.composer?.textView.string == "see u" }
        let draft = open.window.pane.composer?.textView
        let text = draft?.string
        let focused = window.firstResponder === draft
        let rows = table.numberOfRows
        await open.close()
        #expect(text == "see u" && focused)
        #expect(rows == 2)
    }

    @Test(arguments: [false, true])
    func typingAWordInTheListCannotClearSuccessiveNotifications(reopening: Bool) async throws {
        let (open, table, _) = try await inboxWithTwoMentions()
        let window = try #require(open.window.window as? ShellWindow)
        try #require(window.makeFirstResponder(table))
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        if reopening {
            let inbox = try #require(open.window.activityInbox)
            inbox.activityFeed.focusOnEntry()
            #expect(table.selectedRow == -1)
        }
        // E clears the selected item when used as a list shortcut.
        let keys: [(String, UInt16)] = reopening ? [("e", 14), ("a", 0), ("c", 8), ("h", 4)] : [("s", 1), ("e", 14), ("e", 14)]
        for (letter, code) in keys {
            window.sendEvent(try ComposerFocusRealWindowTests.key(letter, window, code: code))
        }
        let query = try #require(window.firstResponder as? NSTextView)
        #expect(query.string == (reopening ? "each" : "see"))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\u{1b}", window, code: 53))
        await open.scene.settle { table.numberOfRows == 2 }
        #expect(query.string.isEmpty && table.numberOfRows == 2)
        await open.close()
    }

    @Test(arguments: [true, false], [true, false])
    func answeringFromActivityOnlyReplacesAnExplicitlySelectedDraft(replace: Bool, loaded: Bool) async throws {
        let (open, table, _) = try await inboxWithTwoMentions()
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        SearchWindowTests.resize(window, to: NSSize(width: 1290, height: 815))
        let inbox = try #require(controller.activityInbox)
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        try #require(window.makeFirstResponder(table))
        try #require(row.accessibilityPerformPress())
        await open.scene.settle { controller.activitySourceShown && window.returningComposer == nil && inbox.activityFeed.canTypeInDetail }
        let draft = try #require(controller.pane.composer)
        let editor = draft.textView
        if loaded { await open.scene.settle { draft.draftRestored } }
        editor.insertText("Save me a seat", replacementRange: editor.selectedRange())
        inbox.focusRows()
        #expect(inbox.activityFeed.canTypeInDetail)
        if replace {
            table.selectAll(nil)
            #expect(window.firstResponder === editor)
        }
        window.sendEvent(try ComposerFocusRealWindowTests.key("5", window, code: 23))
        await open.scene.settle { draft.draftRestored && window.returningComposer == nil }
        #expect(window.firstResponder === editor)
        #expect(editor.string == "5")
        let surface = controller.pane.composerSurface
        #expect(surface.noticeRow.sentence.stringValue.contains("Save me a seat") == !replace)
        if !replace {
            editor.selectAll(nil)
            editor.deleteBackward(nil)
            surface.draftRetry.performClick(nil)
            #expect(editor.string == "Save me a seat")
        }
        await open.close()
    }

    enum ReplyRoute: CaseIterable { case mention, direct, switchToDMs }

    @Test(arguments: ReplyRoute.allCases)
    func activityOffersTheDraftBeforeTheFirstClick(route: ReplyRoute) async throws {
        let (open, table, names) = try await inboxWithTwoMentions(fromHome: true, direct: route != .mention, changeRoom: true)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let row = try #require((0..<table.numberOfRows).compactMap {
            table.view(atColumn: 0, row: $0, makeIfNecessary: true)
        }.first { $0.accessibilityLabel()?.contains(names[0].rawValue) == true })
        try #require(row.accessibilityPerformPress())
        await open.scene.settle { controller.activitySourceShown && open.session.shownRoom == open.rooms[0] && window.returningComposer == nil }
        #expect(window.firstResponder === table)
        if route == .switchToDMs {
            await open.scene.settled { controller.chooseRailTab(.directMessages) }
            await open.scene.settle { open.session.list.selectedRoom == open.rooms[0] }
        }
        let composer = try #require(controller.pane.composer)
        await open.scene.settle { composer.draftRestored }
        let editor = composer.textView
        try #require(window.makeFirstResponder(editor))
        editor.insertText("Yes", replacementRange: editor.selectedRange())
        #expect(editor.string == "Yes")
        #expect(controller.pane.composerSurface.noticeRow.sentence.stringValue.contains("Monday"))
        await open.close()
    }

    enum NextInput: CaseIterable { case roomName, chooseMatch, write, writeAndJump }

    @Test(arguments: NextInput.allCases)
    func homeCannotTakeBackTheKeyboardFromANewerJump(next: NextInput) async throws {
        let (open, table, names) = try await inboxWithTwoMentions(fromHome: true)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        let target = try #require((0..<table.numberOfRows).compactMap {
            table.view(atColumn: 0, row: $0, makeIfNecessary: true)
        }.first { $0.accessibilityLabel()?.contains(names[1].rawValue) == true })
        try #require(target.accessibilityPerformPress())
        await open.scene.settle { controller.activitySourceShown && open.session.shownRoom == open.rooms[1] }
        let news = SceneMessage.text("$change:fabric.test", in: open.rooms[0], body: "Plans changed", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [news])

        controller.chooseRailTab(.home)
        if next == .write || next == .writeAndJump {
            window.sendEvent(try ComposerFocusRealWindowTests.key(" ", window, code: 49))
            window.sendEvent(try ComposerFocusRealWindowTests.key("y", window, code: 16))
        }
        if next != .write {
            try #require(window.shortcuts.perform("navigation.switcher"))
            let field = try #require(window.firstResponder as? NSTextView)
            field.insertText("Room 1", replacementRange: field.selectedRange())
            if next != .roomName { controller.searchField.driver.confirm() }
        }
        await controller.searchField.driver.settled()
        await open.commandsSettled()
        let stillInActivity = controller.activitySourceShown
        let current = open.session.shownRoom
        #expect(!stillInActivity)
        let expected = next == .chooseMatch || next == .writeAndJump ? open.rooms[1] : open.rooms[0]
        #expect(current == expected)
        if next == .roomName {
            let query = controller.searchField.driver.reading.text
            let inSwitcher = controller.searchField.focused && controller.searchField.driver.jumpsToConversations
            #expect(query == "Room 1" && inSwitcher)
        } else if next == .write || next == .writeAndJump {
            if next == .writeAndJump { try await open.showRoomWithRows(open.rooms[0]) }
            await open.scene.settle { controller.pane.composer?.draftRestored == true }
            let editor = try #require(controller.pane.composer?.textView)
            #expect(editor.string == "Monday y")
        }
        await open.close()
    }

    @Test(arguments: [false, true])
    func homeResumesTheReplyInterruptedByAGlanceAtActivity(openSwitcher: Bool) async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let reply = try #require(controller.threadCard.composer)
        await open.scene.settle { reply.draftRestored && controller.threadCard.timeline.readingPlace() != nil }
        reply.textView.insertText("at", replacementRange: reply.textView.selectedRange())
        controller.chooseRailTab(.mentions)
        await open.scene.settle { controller.showsActivityFeedOnly }
        guard case .app(let covered) = controller.publisher.facts else {
            await open.close()
            Issue.record("Missing window attention")
            return
        }
        #expect(covered.alsoShown.isEmpty)
        controller.chooseRailTab(.home)
        window.sendEvent(try ComposerFocusRealWindowTests.key(" ", window, code: 49))
        window.sendEvent(try ComposerFocusRealWindowTests.key("5", window, code: 23))
        if openSwitcher {
            try #require(window.shortcuts.perform("navigation.switcher"))
            let field = try #require(window.firstResponder as? NSTextView)
            field.insertText("Room 1", replacementRange: field.selectedRange())
        }
        await open.scene.settle { controller.activityInbox == nil && window.returningComposer == nil }
        await controller.searchField.driver.settled()
        let keptEditor = controller.threadCard.composer === reply
        #expect(keptEditor)
        if case .app(let restored) = controller.publisher.facts {
            #expect(restored.alsoShown.first?.thread == .thread(root: ThreadCardCompositionTests.root))
        }
        #expect(controller.threadCard.composer?.textView.string == "at 5")
        if openSwitcher {
            let hasFocus = controller.searchField.focused
            #expect(hasFocus)
            #expect(controller.searchField.driver.reading.text == "Room 1")
        } else {
            #expect(window.firstResponder === controller.threadCard.composer?.textView)
        }
        #expect(controller.pane.composer?.textView.string == "")
        await open.close()
    }

    @Test func backAfterHomeReturnsToTheRoomInsteadOfItsEarlierNotification() async throws {
        let (open, table, names) = try await inboxWithTwoMentions(fromHome: true)
        let controller = open.window
        let target = try #require((0..<table.numberOfRows).compactMap {
            table.view(atColumn: 0, row: $0, makeIfNecessary: true)
        }.first { $0.accessibilityLabel()?.contains(names[0].rawValue) == true })
        try #require(target.accessibilityPerformPress())
        await open.scene.settle { controller.activitySourceShown && open.session.shownRoom == open.rooms[0] }
        await open.scene.settled { controller.chooseRailTab(.home) }
        await open.openRoom(open.rooms[1])
        controller.perform(.back)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        #expect(controller.activityInbox == nil)
        #expect(open.session.listView.tab == .home)
        await open.close()
    }

    @Test func backFromAnActivityReplyResumesTheRoomItCovered() async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 2, laterMessages: 2)
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        SearchWindowTests.resize(shell, to: NSSize(width: 1290, height: 815))
        try await open.showRoomWithRows(open.rooms[0])
        let room = try #require(controller.pane.composer)
        await open.scene.settle { room.draftRestored && controller.timeline.readingPlace() != nil }
        try #require(shell.makeFirstResponder(room.textView))
        room.textView.insertText("Meet at nine.", replacementRange: room.textView.selectedRange())
        room.textView.setSelectedRange(NSRange(location: 8, length: 4))
        open.scene.transport.answer(.get, "/_matrix/client/v3/notifications", status: 200, body: #"""
            {"notifications":[{"actions":["notify",{"set_tweak":"highlight"}],"read":false,"room_id":"!room0:fabric.test",
              "ts":1700000200000,"event":{"event_id":"$reply:fabric.test","sender":"@alice:fabric.test",
              "type":"m.room.message","origin_server_ts":1700000200000,
              "content":{"msgtype":"m.text","body":"reply 0","m.mentions":{"user_ids":["@me:fabric.test"]},
                "m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test"}}}}]}
            """#)
        controller.perform(.mentions)
        let inbox = try #require(controller.activityInbox)
        func older() -> NSButton? {
            inbox.activityFeed.subviews.compactMap { $0 as? NSButton }.first {
                !$0.isHidden && $0.isEnabled && $0.title == L10n.activityInboxLoadOlderMentions()
            }
        }
        await open.scene.settle { older() != nil }
        older()?.performClick(nil)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: false) != nil }
        inbox.stepActivity(.next, unreadOnly: false)
        await open.scene.settle { controller.threadCard.content?.root == ThreadCardCompositionTests.root }
        inbox.focusRows()
        controller.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("5", shell, code: 23))
        await open.scene.settle { controller.activityInbox == nil && shell.returningComposer == nil }

        #expect(controller.threadCard.content == nil)
        #expect(controller.pane.composer === room)
        #expect(shell.firstResponder === room.textView)
        #expect(room.textView.string == "Meet at 5.")
        await open.close()
    }

    @Test func anActivityViewNameNeedsAnExplicitCommit() throws {
        let editor = ActivityViewNameController(title: "Printing", summary: "Threads", excludesSearch: false)
        var saved: [String] = []
        editor.isAvailable = { $0 != "Threads" }
        editor.save = { saved.append($0) }
        let window = NSWindow(contentViewController: editor)
        defer { window.orderOut(nil) }
        editor.focus()
        try #require(window.makeFirstResponder(nil))
        #expect(saved.isEmpty)
        func type(_ value: String) {
            editor.name.text = value
            editor.name.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: editor.name.field))
        }
        for invalid in ["  ", " Threads ", String(repeating: "x", count: 61)] {
            type(invalid)
            #expect(!editor.confirm.isEnabled)
            editor.name.onReturn?()
        }
        type("  Print schedule ")
        #expect(editor.confirm.isEnabled)
        editor.name.onReturn?()
        #expect(saved == ["Print schedule"])
    }

    @Test func backFromActivityAnnouncesOnlyTheDirectListItReturnsTo() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        controller.perform(.directMessages)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && open.session.readingSidebar == .people }
        try #require(open.session.readingSidebar == .people)
        await open.scene.settled { controller.perform(.activityInbox) }
        let count = open.scene.announcements.spoken.count
        controller.perform(.back)
        await open.commandsSettled()
        let changes = open.scene.announcements.spoken.dropFirst(count).filter { $0 == L10n.railDirectMessages() || $0 == L10n.railHome() }
        #expect(changes == [L10n.railDirectMessages()])
        #expect(open.session.readingSidebar == .people && open.session.shownRoom == open.rooms[1])
        await open.close()
    }

    @Test func theNoticeFollowsActivityWhenItMovesToTheSidebar() async throws {
        let (open, table, _) = try await inboxWithTwoMentions(fromHome: true)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        window.appearance = NSAppearance(named: .aqua)
        window.layoutIfNeeded()
        let row = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        try #require(row.accessibilityPerformPress())
        await open.scene.settle { controller.activitySourceShown && !controller.split.listItem.isCollapsed }
        try #require(open.session.sidebar.replacement === controller.activityInbox)
        #expect(controller.windowHealth.footer.palette == .mentions)
        await open.scene.settled { controller.chooseRailTab(.home) }
        await open.scene.settle { open.session.sidebar.replacement == nil }
        #expect(open.session.sidebar.replacement == nil && controller.windowHealth.footer.palette == .listPane)
        await open.close()
    }

    @Test(arguments: [508, 707, 921])
    func returningHomeAfterNarrowingAnActivityDetailKeepsTheWindow(width: Int) async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1220, height: 747))
        controller.perform(.activityInbox)
        controller.activitySourceShown = true
        controller.showActivityFeed(true)
        window.layoutIfNeeded()
        try #require(!controller.split.listItem.isCollapsed)
        SearchWindowTests.resize(window, to: NSSize(width: width, height: 747))
        let before = window.frame
        var resizes = 0
        let observation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
            resizes += 1
        }
        await open.scene.settled { controller.chooseRailTab(.home) }
        window.layoutIfNeeded()
        observation.cancel()
        #expect(window.frame == before)
        #expect(resizes == 0)
        #expect(controller.split.listItem.isCollapsed == (width == 508))
        #expect(controller.split.conversationItem.viewController.view.frame.width >= MainSplitViewController.contentMinimum)
        await open.close()
    }

    @Test func backThroughSearchAndActivityReturnsToTheThreadEditor() async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 3, messagesPerRoom: 1)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1320, height: 840))
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let editor = try #require(controller.threadCard.composer?.textView)
        editor.insertText("Before lunch", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 7, length: 5))

        open.scene.transport.answer(.get, "/_matrix/client/v3/notifications", status: 200, body: #"""
            {"notifications":[{"actions":["notify",{"set_tweak":"highlight"}],"read":false,"room_id":"!room1:fabric.test",
              "ts":1700000010000,"event":{"event_id":"$note:fabric.test","sender":"@alice:fabric.test",
              "type":"m.room.message","origin_server_ts":1700000010000,
              "content":{"msgtype":"m.text","body":"Samples?","m.mentions":{"user_ids":["@me:fabric.test"]}}}}]}
            """#)
        controller.perform(.mentions)
        let inbox = try #require(controller.activityInbox)
        let feed = try #require(inbox.view as? ActivityFeedPane)
        func loadOlder() -> NSButton? {
            feed.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.isEnabled && $0.title == L10n.activityInboxLoadOlderMentions() }
        }
        await open.scene.settle { loadOlder() != nil }
        loadOlder()?.performClick(nil)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: false) != nil }
        inbox.stepActivity(.next, unreadOnly: false)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let source = try #require(inbox.opened)
        // Opening the first result moves the feed into the sidebar. Continue
        // traversing it just as when the detail was already open.
        #expect(window.firstResponder === inbox.keyboardTarget)
        let search = try #require(controller.search)
        await open.scene.settled { search.search(for: "message") }
        controller.commitSearchResult(.event(open.account.key, open.rooms[0], try EventId("$m0-0:fabric.test"), .main))
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        #expect(controller.activityInbox == nil)
        controller.perform(.back)
        #expect(search.isOpen)
        controller.perform(.back)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        #expect(controller.activityInbox?.opened == source)
        #expect(controller.activitySourceShown)
        controller.perform(.back)
        await open.scene.settle { ThreadCardCompositionTests.cardIsOpen(open) }
        _ = await open.scene.rest()
        let resumed = try #require(controller.threadCard.composer?.textView)
        #expect(window.firstResponder === resumed)
        resumed.insertText("noon", replacementRange: resumed.selectedRange())
        #expect(resumed.string == "Before noon")
        #expect(controller.pane.composer?.textView.string == "")
        controller.perform(.forward)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        #expect(controller.activityInbox?.opened == source)
        #expect(controller.activitySourceShown)
        controller.perform(.forward)
        #expect(search.isOpen)
        controller.perform(.forward)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        #expect(controller.activityInbox == nil)
        #expect(!search.isOpen)
        await open.close()
    }

    @Test func activityFollowsTextSizeChangesWhileHomeIsOpen() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let window = open.window
        window.perform(.activityInbox)
        let feed = try #require(window.activityInbox?.activityFeed)

        window.perform(.home)
        #expect(window.activityInbox == nil)
        window.applyTextSize(try TextSize(points: 30))
        window.perform(.activityInbox)
        #expect(window.activityInbox?.activityFeed === feed)
        #expect(feed.style.scale == 2)

        window.perform(.home)
        window.perform(.actualSize)
        window.perform(.activityInbox)
        #expect(window.activityInbox?.activityFeed.style.scale == 1)
        await open.close()
    }

    /// A failed request leaves the retry in the empty view. Retrying stores the event and makes
    /// its preview available to both keyboard navigation and VoiceOver. Opening it asks for the missing root.
    @Test func retryingOlderMentionsShowsTheRecoveredMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let path = "/_matrix/client/v3/notifications"
        let root = try EventId("$parent:fabric.test")
        let rootPath = "/_matrix/client/v3/rooms/\(open.rooms[0].rawValue)/event/\(root.rawValue)"
        let wire = open.scene.transport
        wire.hold(.get, rootPath)
        wire.answerOnce(.get, path, status: 400, body: #"{"errcode":"M_UNKNOWN","error":"Try later"}"#)
        wire.answer(.get, path, status: 200, body: #"""
            {"notifications":[{"actions":["notify",{"set_tweak":"highlight"}],"read":false,"room_id":"!room0:fabric.test",
              "ts":1700000010000,"event":{"event_id":"$older:fabric.test","sender":"@alice:fabric.test",
              "type":"m.room.message","origin_server_ts":1700000010000,
              "content":{"msgtype":"m.text","body":"Prints are ready","m.mentions":{"user_ids":["@me:fabric.test"]},
                "m.relates_to":{"rel_type":"m.thread","event_id":"$parent:fabric.test"}}}}]}
            """#)
        open.window.perform(.mentions)
        let inbox = try #require(open.window.activityInbox)
        let feed = try #require(inbox.view as? ActivityFeedPane)
        func action(_ title: String) -> NSButton? {
            feed.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.isEnabled && $0.title == title }
        }
        await open.scene.settle { action(L10n.activityInboxLoadOlderMentions()) != nil }
        let automatic = wire.requests(.get, path).count

        action(L10n.activityInboxLoadOlderMentions())?.performClick(nil)
        await open.scene.settle { action(L10n.mentionsOlderRetry()) != nil }
        action(L10n.mentionsOlderRetry())?.performClick(nil)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: false) == "$older:fabric.test" }
        feed.layoutSubtreeIfNeeded()
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let row = try #require(table.view(atColumn: 0, row: try checkedRow(0, of: table.numberOfRows, "older mentions"), makeIfNecessary: true))
        let label = row.accessibilityLabel()
        let requests = wire.requests(.get, path)
        let pressed = row.accessibilityPerformPress()
        await open.scene.settle { wire.count(.get, rootPath) == 1 }
        let pending = open.window.inspector.content == .thread(open.rooms[0], root: root)
        wire.answerOnce(.get, rootPath, status: 200, body: #"""
            {"event_id":"$parent:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",
             "origin_server_ts":1700000005000,"content":{"msgtype":"m.text","body":"Which prints?"}}
            """#)
        await open.scene.settle { open.window.threadCard.content?.root == root }
        let opened = open.window.threadCard.content?.root
        // The feed can still have keyboard focus after the delayed root arrives.
        // Start with the feed's Clear key. It belongs to the visible reply now.
        let shell = try #require(open.window.window as? ShellWindow)
        inbox.focusRows()
        shell.sendEvent(try ComposerFocusRealWindowTests.key("c", shell, code: 8))
        // Reading the row again leaves the reply visible. Continuing that
        // sentence must not put the notification list into selection mode.
        inbox.focusRows()
        shell.sendEvent(try ComposerFocusRealWindowTests.key(" ", shell, code: 49))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("e", shell, code: 14))
        let reply = open.window.threadCard.composer?.textView.string
        let room = open.window.pane.composer?.textView.string
        await open.close()

        #expect(automatic == 0)
        #expect(requests.map { $0.query("only") } == ["highlight", "highlight"])
        #expect(label?.contains("Prints are ready") == true)
        #expect(pressed)
        #expect(pending)
        #expect(opened == root)
        #expect(reply == "c e" && room?.isEmpty != false)
    }
}
