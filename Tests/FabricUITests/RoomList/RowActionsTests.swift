import AppKit
import class FabricComponents.SidebarListTable
import enum FabricComponents.StandardRowGeometry
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// Slack's actions bar over a hovered row of its DMs list (C34), as the reference Slack shows it (2026-12-05): More
/// actions in a box 8 pt under the row's top and 12 pt in from its trailing edge, replacing any time it would cover while the
/// bar shows; the button opens the row's menu under the bar, and the bar stays while the menu shows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RowActionsTests {
    /// A row of the list with previews that offers the bar shows it only under the pointer: More actions in Slack's
    /// box, named for VoiceOver and its tooltip, with the time hidden while it would collide. A click on the button reaches
    /// the button, which the list lets take it, and the host hears it; one on the box beside it reaches the bar, which
    /// keeps it from the row. While its menu holds the bar it stays when the pointer leaves, and goes with the menu. A
    /// compact row never shows it.
    @Test func hoveredStandardRowShowsSlacksMoreActions() throws {
        // Arrange
        let item = try SidebarListTests.item("Alex Rivera", direct: true, preview: .text(UserText("See you there")))
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 317, height: StandardRowGeometry.height(previewLines: 1)))
        let row = RoomListRowView(frame: host.bounds)
        host.addSubview(row)
        row.appearance = NSAppearance(named: .darkAqua)
        row.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "9:12 AM", avatars: RecordingRoomAvatars())
        var heard: [NSView] = []
        row.onMore = { heard.append($0) }
        row.layoutSubtreeIfNeeded()
        let restingName = row.partFrames.name
        let compact = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 317, height: 28))
        compact.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        compact.onMore = { _ in }
        let press = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))

        // Act
        let atRest = (actions: row.shownActions, time: row.shownParts.contains { $0.part == "time" })
        row.showHover(true)
        row.layoutSubtreeIfNeeded()
        let hovered = row.shownActions
        let parts = row.shownParts.map(\.part)
        let more = try #require(hovered?.buttons.first)
        let button = row.convert(more.bounds, from: more)
        let hit = host.hitTest(NSPoint(x: button.midX, y: host.bounds.height - button.midY))
        let box = try #require(hovered?.box)
        let onPadding = host.hitTest(NSPoint(x: box.minX + 2, y: host.bounds.height - box.midY))
        more.performClick(nil)
        row.holdsActions = true
        row.showHover(false)
        row.layoutSubtreeIfNeeded()
        let held = row.shownActions != nil
        row.holdsActions = false
        row.layoutSubtreeIfNeeded()
        let released = (actions: row.shownActions, time: row.shownParts.contains { $0.part == "time" })
        compact.showHover(true)
        compact.layoutSubtreeIfNeeded()

        // Assert
        #expect(atRest.actions == nil && atRest.time)
        #expect(hovered?.box == NSRect(x: 265, y: 8, width: 40, height: 40))
        #expect(hovered?.buttons.count == 1 && button == NSRect(x: 269, y: 12, width: 32, height: 32), "\(button)")
        #expect(more.toolTip == L10n.sidebarRowMoreActions() && more.accessibilityLabel() == L10n.sidebarRowMoreActions())
        #expect(!parts.contains("time") && row.partFrames.name == restingName)
        #expect(hit === more)
        #expect(onPadding !== row && onPadding?.identifier == RoomListRowView.actionsIdentifier)
        #expect(RoomListTableView(identifier: "test").validateProposedFirstResponder(more, for: press))
        #expect(heard.count == 1 && heard.first === more)
        #expect(held && released.actions == nil && released.time)
        #expect(compact.shownActions == nil)
    }

    /// At a narrow width the bar crosses the first preview line. Keep the row height, the sender and both
    /// baselines and line breaks fixed while the pointer crosses the row.
    @Test(arguments: [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft])
    func hoveringANarrowDMKeepsTextClearOfTheMenuButton(_ direction: NSUserInterfaceLayoutDirection) throws {
        let item = try SidebarListTests.item("Rory Lin", direct: true, preview: .text(UserText("I can review the budget this afternoon.")))
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 229, height: StandardRowGeometry.height(previewLines: 2)))
        row.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "8:12 AM", avatars: RecordingRoomAvatars())
        row.userInterfaceLayoutDirection = direction
        row.onMore = { _ in }
        row.layoutSubtreeIfNeeded()
        let clips = row.previewLineFrames
        let name = row.partFrames.name

        row.showHover(true)
        row.layoutSubtreeIfNeeded()
        let box = try #require(row.shownActions?.box)
        let hovered = row.previewLineFrames
        let overlap = row.shownParts.filter { $0.frame.intersects(box) }.map(\.part)
        #expect(overlap.isEmpty)
        #expect(row.partFrames.name == name)
        #expect(clips.count == 2 && hovered.map { $0.frame.minY } == clips.map { $0.frame.minY })
        #expect(hovered.map(\.text) == clips.map(\.text))

        row.showHover(false)
        row.layoutSubtreeIfNeeded()
        #expect(row.previewLineFrames.map(\.text) == clips.map(\.text))
        #expect(row.previewLineFrames.map(\.frame) == clips.map(\.frame))
        #expect(row.shownParts.contains { $0.part == "time" })
    }

    @Test func quickReadKeepsTheBreakAndIgnoresAnObsoleteButton() throws {
        // Arrange
        let text = "The first chapter is out. Could you take a look at the closing paragraph and see if it lands?"
        let item = try SidebarListTests.item("June Lane", direct: true, preview: .text(UserText(text)))
        let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 486, height: StandardRowGeometry.height(previewLines: 2)))
        row.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "6:14 AM", avatars: RecordingRoomAvatars())
        row.onMore = { _ in }
        var heard: [RowSwipeKind] = []
        row.readAction = RowSwipe(.markRead) { heard.append(.markRead) }
        row.layoutSubtreeIfNeeded()
        let resting = row.previewLineFrames.map(\.text)

        // Act
        row.showHover(true)
        row.layoutSubtreeIfNeeded()

        // Assert
        #expect(row.previewLineFrames.map(\.text) == resting && resting.count == 2)
        let bar = try #require(row.shownActions)
        #expect(bar.buttons.count == 2 && bar.box.width == 72)
        #expect(row.shownParts.allSatisfy { !$0.frame.intersects(bar.box) })
        #expect(bar.buttons.last?.toolTip == L10n.sidebarRowMoreActions())
        let read = try #require(bar.buttons.first)
        #expect(read.toolTip == L10n.cardMarkAsRead())
        read.performClick(nil)
        row.readAction = RowSwipe(.markUnread) { heard.append(.markUnread) }
        row.layoutSubtreeIfNeeded()
        read.performClick(nil)
        #expect(heard == [.markRead])
        let unread = try #require(row.shownActions?.buttons.first)
        #expect(unread.accessibilityLabel() == L10n.cardMarkAsUnread())
        unread.performClick(nil)
        #expect(heard == [.markRead, .markUnread])
        row.prepareForReuse()
        #expect(row.readAction == nil && row.shownActions == nil)
    }

    /// More actions opens the row's own menu as Slack's card under the bar, its trailing edge at the button's. The bar
    /// stays while the pointer is over the card, and when the card closes it stays only if the pointer is back on the row.
    /// The window is wide enough for the 300 pt card to open leftward from the button without the window's margin moving
    /// it.
    @Test func moreActionsOpensTheRowsMenuUnderTheBar() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let design = try RoomId("!design:example.org")
        try await store.joinAll([ListsRoom(room: design, name: "design-reference")])
        let window = RoomListWindow(store: store)
        let list = window.list
        var asked: [SidebarRowID] = []
        list.rowMenu = { row in
            asked.append(row.id)
            let menu = NSMenu()
            menu.addItem(withTitle: "Copy Link to Conversation", action: nil, keyEquivalent: "")
            return menu
        }
        window.window.setContentSize(NSSize(width: 720, height: 600))
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        let index = try #require(list.row(of: design))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView)
        let onRow = row.convert(NSPoint(x: row.bounds.midX - 40, y: row.bounds.midY), to: nil)
        var pointer: CGPoint? = onRow
        list.hover.pointerSource = { pointer }

        // Act
        list.hover.recompute(.move)
        row.layoutSubtreeIfNeeded()
        let more = try #require(row.shownActions?.buttons.first)
        let box = try #require(row.actionsBoxInWindow)
        asked = []
        more.performClick(nil)
        let card = try #require(MenuCard.showing(in: window.window))
        let cardFrame = card.view.convert(card.view.bounds, to: nil)
        let button = more.convert(more.bounds, to: nil)
        pointer = NSPoint(x: cardFrame.midX, y: cardFrame.midY)
        list.hover.recompute(.move)
        let heldOverCard = (hovered: row.hovered, actions: row.shownActions != nil)
        pointer = nil
        card.close(.cancelled)
        let closedAway = row.shownActions
        pointer = onRow
        list.hover.recompute(.move)
        more.performClick(nil)
        MenuCard.showing(in: window.window)?.close(.cancelled)
        let closedOnRow = row.shownActions != nil
        window.close()
        await store.release()

        // Assert
        #expect(asked.first == .room(design, .rooms))
        #expect(card.view.cardMenu.items.map(\.title) == ["Copy Link to Conversation"])
        #expect(cardFrame.maxX == button.maxX, "\(cardFrame) \(button)")
        #expect(cardFrame.maxY == box.minY - 4, "\(cardFrame) \(box)")
        #expect(!heldOverCard.hovered && heldOverCard.actions)
        #expect(closedAway == nil)
        #expect(closedOnRow)
    }

    /// A sidebar card survives a two-finger click's scroll phases and dismisses on a real scroll.
    @Test func rightClickAndShowMenuOpenTheRowsCard() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let design = try RoomId("!design:example.org")
        try await store.joinAll([ListsRoom(room: design, name: "design-reference")])
        let window = RoomListWindow(store: store, deferBacking: false)
        let list = window.list
        list.rowMenu = { _ in
            let menu = NSMenu()
            menu.addItem(withTitle: "Room details", action: nil, keyEquivalent: "")
            return menu
        }
        window.window.setContentSize(NSSize(width: 720, height: 600))
        await window.run { list.displayed.count == 1 && window.scheduler.state == .paused }
        let index = try #require(list.row(of: design))
        let row = try #require(list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView)
        let click = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: click, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        // Act
        let system = list.table.menu(for: event)
        let clicked = MenuCard.showing(in: window.window)
        let clickedFrame = clicked.map { $0.view.convert($0.view.bounds, to: nil) }
        let clickedTitles = clicked?.view.cardMenu.items.map(\.title)
        for phase in [CGScrollPhase.mayBegin, .cancelled, .ended] {
            let gesture = try Self.wheel(phase: phase, delta: 0, in: window.window)
            #expect(MenuCard.routeLocalEvent(gesture, to: clicked) == nil)
            #expect(clicked?.isShown == true)
        }
        let scroll = try Self.wheel(phase: .began, delta: 12, in: window.window)
        #expect(MenuCard.routeLocalEvent(scroll, to: clicked) === scroll)
        #expect(MenuCard.showing(in: window.window) == nil)
        let offered = row.pressTarget.isAccessibilitySelectorAllowed(#selector(NSView.accessibilityPerformShowMenu))
        let performed = row.pressTarget.accessibilityPerformShowMenu()
        // The card opens on the main queue's next turn, which this hop waits behind.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let shown = MenuCard.showing(in: window.window)
        let shownTitles = shown?.view.cardMenu.items.map(\.title)
        let shownFrame = shown.map { $0.view.convert($0.view.bounds, to: nil) }
        let rowFrame = row.convert(row.bounds, to: nil)
        shown?.close(.cancelled)
        window.close()
        await store.release()

        // Assert
        #expect(system == nil)
        #expect(clickedTitles == ["Room details"])
        #expect(clickedFrame.map { $0.minX == click.x && $0.maxY == click.y } == true, "\(String(describing: clickedFrame)) \(click)")
        #expect(offered && performed)
        #expect(shownTitles == ["Room details"])
        #expect(shownFrame.map { $0.maxY <= rowFrame.minY && (rowFrame.minX...rowFrame.midX).contains($0.minX) } == true, "\(String(describing: shownFrame)) \(rowFrame)")
    }

    @Test(arguments: [-1 as Int32, 1])
    func verticalScrollingKeepsItsDirectionAndDeliberateRowSwipesStillWork(_ direction: Int32) throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let table = SidebarListTable(identifier: "rooms")
        window.contentView?.addSubview(table)
        var swipes: [CGFloat] = []
        var phases: [NSEvent.Phase] = []
        var scrolls = 0
        table.onRowSwipe = { delta, phase, _ in
            swipes.append(delta)
            phases.append(phase)
            return true
        }
        table.onOrdinaryScroll = { scrolls += 1 }

        try table.scrollWheel(with: Self.wheel(phase: .began, delta: 1, horizontal: direction * 2, in: window))
        try table.scrollWheel(with: Self.wheel(phase: .changed, delta: 80, horizontal: direction * 55, in: window))
        try table.scrollWheel(with: Self.wheel(phase: .changed, delta: 1, horizontal: direction * 40, in: window))
        try table.scrollWheel(with: Self.wheel(phase: .ended, delta: 0, in: window))
        try table.scrollWheel(with: Self.wheel(phase: nil, delta: 4, horizontal: direction * 12, momentum: .begin, in: window))
        #expect(swipes.isEmpty)
        #expect(scrolls == 4)

        try table.scrollWheel(with: Self.wheel(phase: .began, delta: 1, horizontal: direction * 5, in: window))
        #expect(swipes.isEmpty)
        try table.scrollWheel(with: Self.wheel(phase: .changed, delta: 1, horizontal: direction * 8, in: window))
        try table.scrollWheel(with: Self.wheel(phase: .changed, delta: 40, horizontal: direction * 40, in: window))
        try table.scrollWheel(with: Self.wheel(phase: .ended, delta: 0, in: window))
        try table.scrollWheel(with: Self.wheel(phase: nil, delta: 4, momentum: .begin, in: window))
        #expect(swipes == [13 * CGFloat(direction), 40 * CGFloat(direction), 0])
        #expect(phases == [.began, .changed, .ended])
        #expect(scrolls == 5)
    }

    private static func wheel(
        phase: CGScrollPhase?, delta: Int32, horizontal: Int32 = 0, momentum: CGMomentumScrollPhase = .none, in window: NSWindow
    ) throws -> NSEvent {
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: delta, wheel2: horizontal, wheel3: 0))
        wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        wheel.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        // Quartz field 51 is the event's target window, as in the process-targeted input driver.
        let windowField = try #require(CGEventField(rawValue: 51))
        wheel.setIntegerValueField(windowField, value: Int64(window.windowNumber))
        let event = try #require(NSEvent(cgEvent: wheel))
        try #require(event.windowNumber == window.windowNumber)
        return event
    }
}
