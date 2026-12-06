import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricStore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// The open row through the sidebar's actual window hit test and account commands.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarSwipeCompositionTests {
    /// A full swipe exposes Leave but can't dispatch it. Clicking it asks the same question as the context item.
    @Test func swipeCommandsSlideTheTitleAndUseTheAccountConfirmation() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = open.session.list
        let room = try #require(open.rooms.first)
        let window = try #require(open.window.window)
        window.contentView?.layoutSubtreeIfNeeded()
        open.scene.prompts.confirmation = .cancelled
        let index = try #require(list.row(of: room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let originalName = row.partFrames.name
        let isKey = window.isKeyWindow

        // Act
        let buttons = try Self.reveal(row, in: window)
        let alerts = try #require(buttons.first { $0.title == L10n.cardHideAlerts() })
        let overlap = Self.titleOverlaps(row, buttons: buttons)
        let originalTitleWouldOverlap = buttons.contains { row.convert(originalName, to: nil).intersects($0.convert($0.bounds, to: nil)) }
        let moved = row.partFrames.name.minX < originalName.minX
        let before = open.scene.prompts.confirmations.count
        let alertsClick = await open.scene.settled { Self.click(alerts, in: window) }
        await open.scene.settle { list.displayed.first { $0.id == room }?.alerts == .hidden }
        let currentIndex = try #require(list.row(of: room))
        let currentRow = try #require(list.table.rowView(atRow: currentIndex, makeIfNecessary: true) as? RoomListRowView)
        let currentButtons = try Self.reveal(currentRow, in: window)
        let renamed = currentButtons.contains { $0.title == L10n.cardShowAlerts() }
        let leave = try #require(currentButtons.first { $0.title == L10n.menuLeaveRoom() })
        let leaveClick = await open.scene.settled { Self.click(leave, in: window) }
        let listEntry = try #require(list.rows.first { $0.item?.id == room })
        let menu = try #require(list.rowMenu(listEntry))
        let leaveIndex = try #require(menu.items.firstIndex { $0.title == L10n.sidebarMenuLeaveRoom() })
        await open.scene.settled { menu.performActionForItem(at: leaveIndex) }
        let prompts = open.scene.prompts.confirmations
        let writes = open.scene.transport.count(.post, "/_matrix/client/v3/rooms/\(room.rawValue)/leave")
        await open.close()

        // Assert
        #expect(!isKey)
        #expect(originalTitleWouldOverlap)
        #expect(moved)
        #expect(!overlap)
        #expect(before == 0)
        #expect(alertsClick && renamed && leaveClick)
        #expect(prompts.map(\.confirmTitle) == [AppCopy.leaveConfirm, AppCopy.leaveConfirm])
        #expect(prompts.first?.message == prompts.last?.message)
        #expect(writes == 0)
    }

    /// Twelve independent background windows verify real hit testing, room notification writes, and the updated label.
    @Test(arguments: Array(1...12))
    func realWindowSwipeChangesAlertsAndKeepsTheActionAreaClear(pass: Int) async throws {
        // Arrange
        let open = try await Self.launch()
        let list = open.session.list
        let room = try #require(open.rooms.first)
        let window = try #require(open.window.window)
        list.setDensity(pass.isMultiple(of: 2) ? .standard : .compact)
        window.contentView?.layoutSubtreeIfNeeded()
        let index = try #require(list.row(of: room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let before = try await open.session.surface.notifications.state(of: room)

        // Act
        let buttons = try Self.reveal(row, in: window)
        let button = try #require(buttons.first { $0.title == L10n.cardHideAlerts() })
        let overlap = Self.titleOverlaps(row, buttons: buttons)
        let clicked = await open.scene.settled { Self.click(button, in: window) }
        await open.scene.settle { list.displayed.first { $0.id == room }?.alerts == .hidden }
        let after = try await open.session.surface.notifications.state(of: room)
        let newIndex = try #require(list.row(of: room))
        let newRow = try #require(list.table.rowView(atRow: newIndex, makeIfNecessary: true) as? RoomListRowView)
        let nextButtons = try Self.reveal(newRow, in: window)
        let writes = open.scene.transport.count(.put, RoomNotificationsCompositionTests.overridePath)
        await open.close()

        // Assert
        #expect(!before.alertsHidden && after.alertsHidden, "pass \(pass)")
        #expect(clicked && !overlap, "pass \(pass)")
        #expect(nextButtons.contains { $0.title == L10n.cardShowAlerts() })
        #expect(writes == 1)
    }

    /// The owner's report 6 (2026-11-23, row U1122S): a real click on Hide Alerts in a window that is not key reaches
    /// the action's button outside the test driver's row input, and the alerts are hidden as when the window is key.
    @Test func aPressOnAVisibleActionActsInAWindowThatIsNotKey() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = open.session.list
        let room = try #require(open.rooms.first)
        let window = try #require(open.window.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let index = try #require(list.row(of: room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let buttons = try Self.reveal(row, in: window)
        let button = try #require(buttons.first { $0.title == L10n.cardHideAlerts() })

        // Act
        let isKey = window.isKeyWindow
        await open.scene.settled { button.performClick(nil) }
        await open.scene.settle { list.displayed.first { $0.id == room }?.alerts == .hidden }
        let after = try await open.session.surface.notifications.state(of: room)
        await open.close()

        // Assert
        #expect(!isKey)
        #expect(after.alertsHidden)
    }

    /// AppKit's scroll, selection and key-resign notifications close the mounted strip.
    @Test func windowAndListTransitionsDismissTheRevealedActions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let list = open.session.list
        let window = try #require(open.window.window)
        await open.scene.settle { list.displayed.count == 2 }
        window.contentView?.layoutSubtreeIfNeeded()
        let room = try #require(open.rooms.first)
        let index = try #require(list.row(of: room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let other = try #require(open.rooms.last)
        let clip = try #require(list.table.enclosingScrollView?.contentView)

        // Act
        let first = try Self.reveal(row, in: window)
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        let closedOnScroll = row.swipeActionsView == nil
        let second = try Self.reveal(row, in: window)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        let closedOnResign = row.swipeActionsView == nil
        let third = try Self.reveal(row, in: window)
        let otherIndex = try #require(list.row(of: other))
        await open.scene.settled { list.table.selectRowIndexes(IndexSet(integer: otherIndex), byExtendingSelection: false) }
        let closedOnSelection = row.swipeActionsView == nil
        await open.close()

        // Assert
        #expect(!first.isEmpty && !second.isEmpty && !third.isEmpty)
        #expect(closedOnScroll && closedOnResign && closedOnSelection)
    }

    /// A DM uses the same menu candidates, its menu saying Leave conversation. A server-notice room can't be left through a swipe.
    @Test func directMessagesUseMenuCommandsAndOmitUnsupportedLeave() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let list = open.session.list
        let id = try #require(open.rooms.first)
        let dm = Self.directRow(id, section: .rooms)
        let notice = Self.directRow(id, section: .serverNotices)

        // Act
        let dmTitles = list.rowSwipes(dm).map(\.kind.menuTitle)
        let menuTitles = list.rowMenu(dm)?.items.map(\.title) ?? []
        let noticeTitles = list.rowSwipes(notice).map(\.kind.menuTitle)
        await open.close()

        // Assert
        #expect(dmTitles.contains(L10n.menuLeaveConversation()) && menuTitles.contains(L10n.sidebarMenuLeaveConversation()))
        #expect(dmTitles.filter { $0 != L10n.menuLeaveConversation() }.allSatisfy { menuTitles.contains($0) })
        #expect(noticeTitles.contains(L10n.cardHideAlerts()))
        #expect(!noticeTitles.contains(L10n.menuLeaveConversation()))
    }

    /// Supplies a joined direct row with the list model's ordinary or server-notice fact.
    private static func directRow(_ id: RoomId, section: ListSection) -> SidebarRow {
        let item = RoomListItem(
            id: id, section: section, title: .plain(UserText("Direct conversation")), avatar: .none, preview: .none,
            badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy)
        return .room(item, in: .directMessages)
    }

    /// Uses the same room-notification wire fixture as the Details surface.
    private static func launch() async throws -> OpenWindow {
        let rules = RoomNotificationsCompositionTests.self
        let name = SceneState(
            type: "m.room.name", content: #"{"name":"A long conversation title whose text reaches the sidebar's trailing column"}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [name]]) { scene, _ in
            rules.script(scene.transport, before: rules.ruleset(), after: rules.ruleset(override: [rules.muteRule]), put: rules.overridePath)
        }
        await open.waitUntilOwned()
        await rules.untilStored(rules.ruleset(), in: open)
        await open.scene.settle { !open.session.list.displayed.isEmpty }
        return open
    }

    /// The driver's scroll phases start at the row which AppKit finds at this window coordinate.
    private static func reveal(_ row: RoomListRowView, in window: NSWindow) throws -> [NSButton] {
        let start = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        try #require(SuiteDriverCommands.swipeRow(at: start, in: window, distance: -240))
        window.contentView?.layoutSubtreeIfNeeded()
        return try #require(row.swipeActionsView).buttons
    }

    /// Reads actual title and button bounds in the same window space.
    private static func titleOverlaps(_ row: RoomListRowView, buttons: [NSButton]) -> Bool {
        let title = row.convert(row.partFrames.name, to: nil)
        return buttons.contains { title.intersects($0.convert($0.bounds, to: nil)) }
    }

    /// Uses the in-app driver's hit test and native button target-action.
    private static func click(_ button: NSButton, in window: NSWindow) -> Bool {
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        return SuiteDriverCommands.clickRowButton(at: point, in: window)
    }
}
