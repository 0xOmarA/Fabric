import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPlatform
import FabricPresentation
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
        let window = SwipeWindow(list: list)
        open.scene.prompts.confirmation = .cancelled
        let index = try #require(list.row(of: room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let originalName = row.partFrames.name

        // Act
        let buttons = try Self.reveal(row, in: window)
        let alerts = try #require(buttons.first { $0.title == L10n.menuHideAlerts() })
        let overlap = Self.titleOverlaps(row, buttons: buttons)
        let moved = row.partFrames.name.minX < originalName.minX
        let before = open.scene.prompts.confirmations.count
        let alertsClick = await open.scene.settled { Self.click(alerts, in: window) }
        await open.scene.settle { list.displayed.first { $0.id == room }?.alerts == .hidden }
        let currentIndex = try #require(list.row(of: room))
        let currentRow = try #require(list.table.rowView(atRow: currentIndex, makeIfNecessary: true) as? RoomListRowView)
        let currentButtons = try Self.reveal(currentRow, in: window)
        let renamed = currentButtons.contains { $0.title == L10n.menuShowAlerts() }
        let leave = try #require(currentButtons.first { $0.title == L10n.menuLeaveRoom() })
        let leaveClick = await open.scene.settled { Self.click(leave, in: window) }
        let listEntry = try #require(list.rows.first { $0.item?.id == room })
        let menu = try #require(list.rowMenu(listEntry))
        let leaveIndex = try #require(menu.items.firstIndex { $0.title == L10n.menuLeaveConversation() })
        await open.scene.settled { menu.performActionForItem(at: leaveIndex) }
        let prompts = open.scene.prompts.confirmations
        let writes = open.scene.transport.count(.post, "/_matrix/client/v3/rooms/\(room.rawValue)/leave")
        window.close()
        await open.close()

        // Assert
        #expect(moved && !overlap)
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
        let window = SwipeWindow(list: list)
        let index = try #require(list.row(of: room))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)
        let before = try await open.session.surface.notifications.state(of: room)

        // Act
        let buttons = try Self.reveal(row, in: window)
        let button = try #require(buttons.first { $0.title == L10n.menuHideAlerts() })
        let overlap = Self.titleOverlaps(row, buttons: buttons)
        let clicked = await open.scene.settled { Self.click(button, in: window) }
        await open.scene.settle { list.displayed.first { $0.id == room }?.alerts == .hidden }
        let after = try await open.session.surface.notifications.state(of: room)
        let newIndex = try #require(list.row(of: room))
        let newRow = try #require(list.table.rowView(atRow: newIndex, makeIfNecessary: true) as? RoomListRowView)
        let nextButtons = try Self.reveal(newRow, in: window)
        let writes = open.scene.transport.count(.put, RoomNotificationsCompositionTests.overridePath)
        window.close()
        await open.close()

        // Assert
        #expect(!before.alertsHidden && after.alertsHidden, "pass \(pass)")
        #expect(clicked && !overlap, "pass \(pass)")
        #expect(nextButtons.contains { $0.title == L10n.menuShowAlerts() })
        #expect(writes == 1)
    }

    /// Uses the same room-notification wire fixture as the Details surface.
    private static func launch() async throws -> OpenWindow {
        let rules = RoomNotificationsCompositionTests.self
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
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

    /// A real AppKit window that reports key for input under test without ordering or activating itself.
    private final class SwipeWindow: NSWindow {
        /// The synthetic gesture is permitted without taking the user's keyboard.
        override var isKeyWindow: Bool { true }

        /// Mounts the production list and its table in an unpresented window.
        init(list: RoomListViewController) {
            super.init(contentRect: CGRect(x: 120, y: 80, width: 280, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            contentViewController = list
            list.view.layoutSubtreeIfNeeded()
        }
    }
}
