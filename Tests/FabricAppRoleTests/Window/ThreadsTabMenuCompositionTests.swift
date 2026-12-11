import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A Threads tab card's menu in the production window (R8): a secondary click on the card's top or its "Show N more
/// replies" line offers View thread and Copy Link; a secondary click on one of its message rows does not offer the card's
/// menu. Copy Link puts the root's permalink on the window's pasteboard; View thread opens the thread in the panel.
/// Neither sends a receipt, a read marker or a typing notice. The click event is handed to the table, never posted. The
/// card's top says its thread to VoiceOver and opens it on a press; a card shows Slack's ⋯ on hover with the same menu.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabMenuCompositionTests {
    /// A reply's message menu uses the thread receipt while the root's menu uses the room receipt.
    @Test func threadsMessageMenusReadTheScopeOfEachMessage() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let root = ThreadCardCompositionTests.root
        let reply = ThreadCardCompositionTests.reply
        let replyContent = ThreadRootFetchCompositionTests.threadReply("reply", to: root)
        let messages = [
            SceneMessage.ownText(root.rawValue, in: room, body: "root", at: 1_700_000_100_000),
            SceneMessage(room: room, id: reply.rawValue, type: "m.room.message", content: replyContent, timestamp: 1_700_000_200_000, sender: AppScene.me),
        ]
        let carol = try UserId("@carol:fabric.test")
        let json = #"{"\#(root.rawValue)":{"m.read":{"\#(carol.rawValue)":{"thread_id":"main"}}},"\#(reply.rawValue)":{"m.read":{"\#(AppScene.alice.rawValue)":{"thread_id":"\#(root.rawValue)"}}}}"#
        let content = try EventContentView(JSONDocument.parse(Array(json.utf8)).root)
        let receipts = ReceiptEntry.entries(of: content).compactMap { entry -> ReceiptEntry? in
            guard case .valid(let receipt, _) = entry else { return nil }
            return receipt
        }
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], extra: messages) { scene, account in
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("receipts"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive([ThreadLiveReply(event: reply, root: root)], batch: batch, in: &txn)
                try ReceiptIngest(account: AppScene.me).apply(receipts, room: room, in: &txn)
            }
        }
        try await open.showRoomWithRows(room)
        open.window.perform(.threads)
        let tab = try #require(open.window.threadsTab)
        await open.scene.settle { tab.rows.contains { $0.item?.shownEvent == reply } }
        tab.view.layoutSubtreeIfNeeded()
        let seenByOne = L10n.actionsMenuSeenBy(count: 1)

        // Act
        func reader(of event: EventId) async throws -> UserId? {
            let index = try #require(tab.rows.firstIndex { $0.item?.shownEvent == event })
            let row = try #require(tab.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
            let menu = try #require(row.messageMenu())
            await open.scene.settle { menu.items.contains { $0.title == seenByOne && $0.submenu != nil } }
            let entry = menu.items.first { $0.title == seenByOne }?.submenu?.items.first
            return (entry?.representedObject as? SeenByPerson)?.user
        }
        let rootReader = try await reader(of: root)
        let replyReader = try await reader(of: reply)
        await open.close()

        // Assert
        #expect(rootReader == carol)
        #expect(replyReader == AppScene.alice)
    }

    @Test func aCardsMenuOffersViewThreadAndCopyLinkAndSendsNothing() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3)
        try await open.showRoomWithRows(open.rooms[0])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        open.window.perform(.threads)
        let root = ThreadCardCompositionTests.root
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.root == root && $0.id.place == .more } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let top = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .top })
        let more = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .more })
        let message = try #require(tab.rows.firstIndex { $0.item != nil })
        let sentBefore = Self.seenByOthers(in: open)

        // Act
        let onTop = tab.table.menu(for: try Self.secondaryClick(onRow: top, of: tab))
        let onMore = tab.table.menu(for: try Self.secondaryClick(onRow: more, of: tab))
        let onMessage = tab.table.menu(for: try Self.secondaryClick(onRow: message, of: tab))
        let menu = try #require(onTop)
        Self.choose(L10n.actionCopyLink(), in: menu)
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let copied = pasteboard.string(forType: .string)
        Self.choose(L10n.actionsViewThread(), in: menu)
        await open.scene.settle { open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) } }
        let opened = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) }
        let sentAfter = Self.seenByOthers(in: open)
        await open.close()

        // Assert
        let titles = [L10n.actionsViewThread(), L10n.actionCopyLink()]
        #expect(onTop?.items.map(\.title) == titles)
        #expect(onMore?.items.map(\.title) == titles)
        #expect(onMessage?.items.map(\.title) != titles)
        #expect(copied?.contains(root.rawValue.replacingOccurrences(of: "$", with: "%24")) == true || copied?.contains(root.rawValue) == true, "\(String(describing: copied))")
        #expect(opened)
        #expect(sentAfter == sentBefore)
    }

    /// A card's top tells VoiceOver its thread as the list reads it (its root, reply count and unread state), and a press on
    /// it opens the thread in the panel, as View thread does, sending nothing another person sees; selecting the top
    /// alone opens nothing (selection is not reading). Both go through the row's press target: the row view itself is
    /// no element and has no name (the window's accessibility audit, `elementIsTableCell`).
    @Test func aCardsTopSaysItsThreadAndItsPressOpensIt() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        let root = ThreadCardCompositionTests.root
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.root == root && $0.id.place == .more } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let top = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .top })
        let topView = try #require(tab.table.rowView(atRow: top, makeIfNecessary: true))
        let target = try #require(topView.subviews.compactMap { $0 as? RowPressTarget }.first { !$0.isHidden })
        let expected = try #require(tab.displayed.first { $0.id == root }.map(tab.text(of:)))
        let sentBefore = Self.seenByOthers(in: open)

        // Act
        let said = target.accessibilityLabel()
        let rowIsAnElement = topView.isAccessibilityElement() || !(topView.accessibilityLabel() ?? "").isEmpty
        tab.table.selectRowIndexes(IndexSet(integer: top), byExtendingSelection: false)
        _ = await open.scene.rest()
        let openedBySelecting = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) }
        let pressed = target.accessibilityPerformPress()
        await open.scene.settle { open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) } }
        let opened = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) }
        let sentAfter = Self.seenByOthers(in: open)
        await open.close()

        // Assert
        #expect(said == expected, "\(String(describing: said)) is not \(expected)")
        #expect(!rowIsAnElement, "the card's top row view is an element or names itself, which the accessibility audit refuses")
        #expect(!openedBySelecting)
        #expect(pressed)
        #expect(opened)
        #expect(sentAfter == sentBefore)
    }

    /// Over a card's root the pointer brings Slack's Threads view bar (C51): Add Reaction, Open in conversation, View
    /// thread, Forward…, Reply and More, rising over the card's top edge 18 pt inside its trailing edge; its More opens the
    /// root's message menu less the bar's actions, with Mark unread and the replies' notifications, as Slack's does, its
    /// items going to the window; over the field between cards it goes. The card's top offers View thread and Copy Link to VoiceOver as actions, and View thread there opens
    /// the thread. Nothing another person sees is sent.
    @Test func aCardsMoreButtonShowsOnHoverWithTheCardsMenu() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        let root = ThreadCardCompositionTests.root
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.root == root && $0.id.place == .more } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let top = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .top })
        let gap = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .gap })
        let message = try #require(tab.rows.firstIndex { $0.id.root == root && $0.item != nil })
        var popped: [String] = []
        var poppedMenu: NSMenu?
        var performed: [TimelineRowAction] = []
        tab.popUpCardMenu = { menu, _ in
            popped = menu.items.map(\.title)
            poppedMenu = menu
        }
        tab.performRowAction = { action, _, _ in performed.append(action) }
        let topView = try #require(tab.table.rowView(atRow: top, makeIfNecessary: true))
        let target = try #require(topView.subviews.compactMap { $0 as? RowPressTarget }.first { !$0.isHidden })
        let sentBefore = Self.seenByOthers(in: open)

        // Act
        tab.hoverCard(atRow: message)
        let shown = !tab.cardBar.isHidden && tab.hoveredCard == root
        let bar = tab.table.convert(tab.cardBar.frame, from: tab.view)
        let edge = tab.table.rect(ofRow: top)
        tab.cardBar.cellButtons.last?.performClick(nil)
        await open.scene.settle { !popped.isEmpty }
        if let menu = poppedMenu, let unread = menu.items.firstIndex(where: { $0.title == L10n.messageMenuMarkUnread() }) {
            menu.performActionForItem(at: unread)
        }
        tab.hoverCard(atRow: gap)
        let goneOverField = tab.cardBar.isHidden && tab.hoveredCard == nil
        let actions = target.accessibilityCustomActions() ?? []
        _ = actions.first?.handler?()
        await open.scene.settle { open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) } }
        let opened = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) }
        let sentAfter = Self.seenByOthers(in: open)
        await open.close()

        // Assert
        let titles = [L10n.actionsViewThread(), L10n.actionCopyLink()]
        #expect(shown)
        #expect(tab.cardBar.cells == ThreadListViewController.rootBarCells)
        #expect(abs(bar.maxX - (edge.maxX - 18)) < 0.5, "\(bar) on \(edge)")
        #expect(abs(bar.minY - (edge.minY - ThreadListViewController.rootBarRise)) < 0.5, "\(bar) on \(edge)")
        let barActions = [L10n.actionsMenuAddReaction(), L10n.messageMenuReplyInThread(), L10n.messageMenuForward(), L10n.actionReply()]
        #expect(popped.contains(L10n.messageMenuCopyLink()), "\(popped)")
        #expect(popped.contains { [L10n.activityInboxUnfollowThread(), L10n.activityInboxFollowThread()].contains($0) }, "\(popped)")
        #expect(!popped.contains { barActions.contains($0) }, "\(popped)")
        #expect(popped.contains(L10n.messageMenuMarkUnread()), "\(popped)")
        #expect(performed == [.markUnreadFromHere])
        #expect(goneOverField)
        #expect(actions.map(\.name) == titles)
        #expect(opened)
        #expect(sentAfter == sentBefore)
    }

    /// Row B49: the card top's VoiceOver actions, asked for through the getter as an outside client asks, offer View
    /// thread, and performing it (or pressing the top) answers the call before the window changes, then opens the thread.
    /// An opening during the call is what the Accessibility server reports as a failed action (AXError -25200).
    @Test func aCardTopsViewThreadActionAnswersThenOpensTheThread() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        let root = ThreadCardCompositionTests.root
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.root == root && $0.id.place == .more } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let top = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .top })
        let topView = try #require(tab.table.rowView(atRow: top, makeIfNecessary: true))
        let target = try #require(topView.subviews.compactMap { $0 as? RowPressTarget }.first { !$0.isHidden })
        let opened = { open.window.inspector.content == .thread(open.rooms[0], root: root) && open.window.split.isRightCardShown }

        // Act
        let viewThread = try #require(target.accessibilityCustomActions()?.first { $0.name == L10n.actionsViewThread() })
        let answered = viewThread.handler?() ?? false
        let openDuringTheAction = opened()
        await open.scene.settle { opened() }
        let openedByTheAction = opened()
        open.window.closeThread()
        _ = await open.scene.rest()
        let pressed = target.accessibilityPerformPress()
        let openDuringThePress = opened()
        await open.scene.settle { opened() }
        let openedByThePress = opened()
        await open.close()

        // Assert
        #expect(answered)
        #expect(!openDuringTheAction, "View thread changed the window while its call waited for its answer")
        #expect(openedByTheAction)
        #expect(pressed)
        #expect(!openDuringThePress, "the press changed the window while its call waited for its answer")
        #expect(openedByThePress)
    }

    /// A secondary-click event at the middle of the table's row `row` (never posted).
    static func secondaryClick(onRow row: Int, of tab: ThreadListViewController) throws -> NSEvent {
        let rect = tab.table.rect(ofRow: row)
        let point = tab.table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        return try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// Performs `menu`'s item titled `title`, as a person's pick does.
    static func choose(_ title: String, in menu: NSMenu) {
        guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
            Issue.record("no \(title) in \(menu.items.map(\.title))")
            return
        }
        menu.performActionForItem(at: index)
    }

    /// What another person could see that the scene's server received: receipts, read markers and typing notices.
    static func seenByOthers(in open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") || $0.contains("/typing/") }
    }
}
