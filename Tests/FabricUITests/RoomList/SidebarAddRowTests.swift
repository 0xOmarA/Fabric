import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The rooms section's Add row, Slack's Add channels at the end of its Channels (the reference Slack, 2026-12-05): it
/// ends the expanded Rooms section in Slack's look, the arrows stop on it, and a press, Return or VoiceOver's press
/// opens its menu under the row, the card's trailing edge at the row's pill's, with no hover on the row meanwhile.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarAddRowTests {
    /// Alpha and Beta in Rooms and Zed in Low Priority, which starts collapsed.
    static func scene() async throws -> (RoomListWindow, ListsStore) {
        let store = try await ListsStore.make()
        try await store.joinAll([Self.alpha, Self.beta, Self.zed].map { ListsRoom(room: $0, name: SidebarListControllerTests.name(of: $0)) })
        try await store.syncRoomAccountData(Self.zed, type: "m.tag", content: #"{"tags":{"m.lowpriority":{}}}"#)
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 3 && list.displayed.contains { $0.section == .lowPriority } && window.scheduler.state == .paused }
        return (window, store)
    }

    /// The rooms.
    static let alpha = SidebarListControllerTests.id("alpha"), beta = SidebarListControllerTests.id("beta"), zed = SidebarListControllerTests.id("zed")

    /// The list's Add row view, made if it is not loaded.
    static func addRow(_ list: RoomListViewController) throws -> SidebarAddRowView {
        let index = try #require(list.rows.firstIndex { $0.id == .add(.rooms) })
        return try #require(list.table.rowView(atRow: index, makeIfNecessary: true) as? SidebarAddRowView)
    }

    /// The Rooms section ends in its Add row, before Low Priority's header: a compact row's 28 pt, its 16 pt tile in the
    /// glyph column 6 pt down, filled as the find field is, its + in the rows' ink, and "Add rooms" where the rows'
    /// names start, in their font and ink; VoiceOver reads it as a button named for it.
    @Test func roomsEndInTheAddRowInSlacksLook() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list

        // Act
        let ids = list.rows.map(\.id)
        let view = try Self.addRow(list)
        let index = try #require(list.rows.firstIndex { $0.id == .add(.rooms) })
        let height = list.table.rect(ofRow: index).height
        view.layoutSubtreeIfNeeded()
        let appearance = DesignAppearance(view.effectiveAppearance, contrast: .standard)
        let (fill, ink) = view.tileColours
        let style = view.titleStyle
        window.close()
        await store.release()

        // Assert
        #expect(ids == [.header(.rooms), .room(Self.alpha, .rooms), .room(Self.beta, .rooms), .add(.rooms), .header(.lowPriority)])
        #expect(height == 28)
        #expect(view.tileFrame == NSRect(x: 32, y: 6, width: 16, height: 16))
        #expect(view.titleFrame.minX == RoomListRowView.compactNameX(rowWidth: view.bounds.width))
        #expect(view.title == L10n.sidebarAddRooms())
        #expect(fill == FabricColor.resolved(.listField, in: appearance).color)
        #expect(ink == FabricColor.resolved(.listText, in: appearance).color && style.colour == ink)
        #expect(style.font == FabricFont.font(.listRow, list: .medium))
        #expect(view.pressTarget.accessibilityRole() == .button && view.pressTarget.accessibilityLabel() == L10n.sidebarAddRooms())
    }

    /// VoiceOver's press on the row opens the menu the window gives for it as Slack's card, flush under the row's pill
    /// with its trailing edge at the pill's and at least Slack's 200 pt wide; the row draws no hover while the card
    /// shows, and once the card closes the hover is the pointer's again.
    @Test func itsPressOpensItsMenuUnderTheRow() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list
        var asked: [SidebarRowID] = []
        list.rowMenu = { row in
            asked.append(row.id)
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "Create", action: nil, keyEquivalent: ""))
            return menu
        }
        let view = try Self.addRow(list)
        view.showHover(true)

        // Act
        let pressed = view.pressTarget.accessibilityPerformPress()
        let card = try #require(MenuCard.showing(in: window.window))
        let content = try #require(window.window.contentView)
        let pill = content.convert(view.menuAnchor.bounds, from: view.menuAnchor)
        let frame = card.view.frame
        let hoverWhileShown = (view.hovered, view.showsHover)
        card.close(.cancelled)
        let shownAfter = view.menuShown
        window.close()
        await store.release()

        // Assert
        #expect(pressed)
        #expect(asked == [.add(.rooms)])
        #expect(frame.maxX == pill.maxX && frame.width >= 200, "\(frame) \(pill)")
        #expect((content.isFlipped ? frame.minY == pill.maxY : frame.maxY == pill.minY), "\(frame) \(pill)")
        #expect(pill.width == view.bounds.width - 16 && pill.height == 28)
        #expect(hoverWhileShown == (true, false))
        #expect(!shownAfter)
    }

    /// Down from the last room puts the keyboard cursor on the Add row, which draws the rows' ring and takes VoiceOver's
    /// focus; Down goes on to the next header and Up comes back; Return opens its menu; Left folds Rooms away under the
    /// cursor, which goes up to Rooms' header.
    @Test func theArrowsStopOnItAndReturnOpensItsMenu() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list
        var asked: [SidebarRowID] = []
        list.rowMenu = { row in
            asked.append(row.id)
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "Create", action: nil, keyEquivalent: ""))
            return menu
        }
        _ = window.window.makeFirstResponder(list.table)
        let beta = try #require(SidebarListControllerTests.index(of: Self.beta, in: .rooms, list))
        list.table.selectRowIndexes(IndexSet(integer: beta), byExtendingSelection: false)
        let down = SidebarListControllerTests.arrow(NSDownArrowFunctionKey, 125), up = SidebarListControllerTests.arrow(NSUpArrowFunctionKey, 126)
        let left = SidebarListControllerTests.arrow(NSLeftArrowFunctionKey, 123)
        let before = window.poster.posts.count

        // Act
        list.table.keyDown(with: down)
        let view = try Self.addRow(list)
        let onAdd = (list.focusedMark, list.focusedHeader, view.keyboardFocused, SidebarListControllerTests.selectedRow(list))
        let announced = window.poster.posts.dropFirst(before).contains { $0.notification == .focusedUIElementChanged && $0.element as AnyObject === view.pressTarget }
        list.table.keyDown(with: down)
        let onLowPriority = list.focusedHeader
        list.table.keyDown(with: up)
        let back = list.focusedMark
        let opened = list.openUnderCursor()
        let card = MenuCard.showing(in: window.window)
        card?.close(.cancelled)
        list.table.keyDown(with: left)
        let folded = (list.collapsed.contains(.rooms), list.focusedHeader, list.rows.contains { $0.id == .add(.rooms) })
        window.close()
        await store.release()

        // Assert
        #expect(onAdd.0 == .add(.rooms) && onAdd.1 == nil && onAdd.2 && onAdd.3 == .room(Self.beta, .rooms))
        #expect(announced)
        #expect(onLowPriority == .lowPriority)
        #expect(back == .add(.rooms))
        #expect(opened && card != nil && asked == [.add(.rooms)])
        #expect(folded.0 && folded.1 == .rooms && !folded.2)
    }

    /// Words in the find field take the Add row away with the rows they do not match, and it comes back with them.
    @Test func findingTakesTheAddRowAway() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list

        // Act
        SidebarFindTests.find("alp", in: list)
        let finding = list.rows.map(\.id)
        SidebarFindTests.find("", in: list)
        let cleared = list.rows.contains { $0.id == .add(.rooms) }
        window.close()
        await store.release()

        // Assert
        #expect(!finding.contains(.add(.rooms)) && finding.contains(.room(Self.alpha, .rooms)))
        #expect(cleared)
    }
}
