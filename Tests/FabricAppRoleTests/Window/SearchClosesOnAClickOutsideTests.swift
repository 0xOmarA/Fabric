import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The toolbar's open suggestions close on one click anywhere outside the field and the panel, as Slack's do (the
/// owner's report of 2026-11-24: after a click in the search field, a click in the gap between the message box and the
/// list pane, and in most other places, left search open; only the few views that take the keyboard closed it).
///
/// In the production window, with "budget" typed into the field from the message box, one mouse-down is sent at a
/// point of each place, computed from that place's frame: the window's watcher hears it first, as AppKit's event
/// monitors do, and the window then delivers it by AppKit's steps (the view hit takes the keyboard if it takes one, and
/// the control hit does what its click does). A mouse-down sent through `NSApp.sendEvent` ends a test process before
/// its scene settles (`RailClickCompositionTests.click`), so the delivery is played step by step. After the click,
/// search is closed, "budget" is still in the field, the click did what it does with search closed, and the keyboard
/// is where the click put it, or in the message box where it was before search opened. A click in the field or the
/// panel leaves search open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchClosesOnAClickOutsideTests {
    /// A place of the window, or of another window of the app, that a click lands on.
    enum Place: String, CaseIterable, CustomStringConvertible {
        case railGap, railTile, listRow, listPaneBelowRows, gapBetweenListPaneAndMessageBox, headerTitleRow, headerTabRow
        case message, messageBox, detailsPanel, titleBarEmpty, anotherWindow
        case insideField, insidePanel

        var description: String { rawValue }

        /// Whether a click here leaves search open.
        var keepsSearchOpen: Bool {
            self == .insideField || self == .insidePanel
        }
    }

    @Test(arguments: Place.allCases)
    func oneClickOutsideTheFieldAndPanelClosesSearchAndDoesItsOwnWork(_ place: Place) async throws {
        // Arrange
        let (open, field) = try await SearchPanelWindowTests.launch(rooms: 2, messages: 3)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        try await open.showRoomWithRows(open.rooms[0])
        if place == .detailsPanel {
            controller.perform(.members)
            await open.scene.settled {}
        }
        let composer = try #require(controller.pane.composer?.textView)
        window.makeFirstResponder(composer)
        await SearchPanelWindowTests.type("budget", open, field)
        window.layoutIfNeeded()
        let panelFrame = field.driver.panel.convert(field.driver.panel.bounds, to: nil)
        let openBefore = !field.driver.panel.isHidden && field.focused && field.watchesClicksOutside
        let target = try Self.target(of: place, in: open)
        let other = place == .anotherWindow ? NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true) : nil
        other?.isReleasedWhenClosed = false
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: target.point, modifierFlags: [], timestamp: 0, windowNumber: (other ?? window).windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))

        // Act
        field.pointerWentDown(down)
        let hit = place.keepsSearchOpen || other != nil ? nil : Self.deliver(down, in: window)
        let pressed = await Self.press(target.control, in: open)
        await field.driver.settled()
        await open.scene.settled {}
        let after = (
            hidden: field.driver.panel.isHidden, focused: field.focused, watching: field.watchesClicksOutside,
            text: field.field.stringValue, responder: window.firstResponder,
            shown: open.session.shownRoom, tab: open.session.listView.tab, headerTab: controller.header.selectedTab
        )
        other?.close()
        await open.close()

        // Assert
        #expect(openBefore)
        #expect(place.keepsSearchOpen || other != nil || !panelFrame.contains(target.point), "\(place) lies under the panel")
        #expect(after.text == "budget")
        if place.keepsSearchOpen {
            #expect(!after.hidden && after.focused && after.watching)
            return
        }
        #expect(after.hidden && !after.focused && !after.watching)
        #expect(pressed == (target.control != nil))
        switch place {
        case .listRow:
            #expect(after.shown == open.rooms[1])
        case .railTile:
            #expect(after.tab == .mentions && after.shown == open.rooms[0])
        case .messageBox:
            #expect(after.responder === composer)
        default:
            let takesKeyboard = hit.map { $0.acceptsFirstResponder } ?? false
            #expect(after.shown == open.rooms[0] && after.tab == .home && after.headerTab == .messages)
            #expect(takesKeyboard ? after.responder === hit : after.responder === composer)
        }
    }

    /// Where the click lands, in its window's coordinates, and the control there whose click does something.
    struct Target {
        /// The point.
        let point: CGPoint
        /// What the click does there with search closed, if it does something.
        let control: Control?
    }

    /// What a click on a control does.
    enum Control {
        /// The button's action runs.
        case button(NSButton)
        /// The list's row is chosen, as the list's own mouse-down chooses it.
        case row(NSTableView, Int)
    }

    /// The point of `place`, computed from the frames of the views drawn there.
    static func target(of place: Place, in open: OpenWindow) throws -> Target {
        let controller = open.window
        let shell = controller.shell
        let composer = try #require(controller.pane.composer?.textView)
        let box = frame(of: composer)
        let listPane = frame(of: shell.listPane.view)
        switch place {
        case .railGap:
            let rail = frame(of: shell.rail)
            let lastTab = frame(of: try #require(shell.rail.tabTiles.last))
            return Target(point: CGPoint(x: rail.midX, y: (lastTab.minY + rail.minY) / 2), control: nil)
        case .railTile:
            let tile = try #require(shell.rail.mentionsTile)
            return Target(point: centre(of: frame(of: tile)), control: .button(tile))
        case .listRow:
            let table = open.session.list.table
            let row = try #require(open.session.list.rows.firstIndex { $0.item?.id == open.rooms[1] })
            let rect = table.convert(table.rect(ofRow: row), to: nil)
            return Target(point: CGPoint(x: rect.midX, y: rect.midY), control: .row(table, row))
        case .listPaneBelowRows:
            let table = open.session.list.table
            let last = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil)
            return Target(point: CGPoint(x: listPane.midX, y: (last.minY + listPane.minY) / 2), control: nil)
        case .gapBetweenListPaneAndMessageBox:
            return Target(point: CGPoint(x: (listPane.maxX + box.minX) / 2, y: box.midY), control: nil)
        case .headerTitleRow:
            // The header's trailing padding: its leading part lies under the panel, which hangs from the field.
            let header = frame(of: controller.header)
            return Target(point: CGPoint(x: header.maxX - 4, y: header.maxY - ConversationHeaderView.titleRow / 2), control: nil)
        case .headerTabRow:
            let header = frame(of: controller.header)
            return Target(point: CGPoint(x: header.maxX - 4, y: header.minY + ConversationHeaderView.tabCentreAboveHairline), control: nil)
        case .message:
            let table = controller.timeline.table
            let rect = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil)
            return Target(point: CGPoint(x: rect.minX + 12, y: rect.midY), control: nil)
        case .messageBox:
            return Target(point: centre(of: box), control: nil)
        case .detailsPanel:
            let card = frame(of: shell.rightCard.view)
            return Target(point: CGPoint(x: card.midX, y: box.midY), control: nil)
        case .titleBarEmpty:
            let field = frame(of: controller.searchField.field)
            return Target(point: CGPoint(x: (listPane.minX + field.minX) / 2, y: field.midY), control: nil)
        case .anotherWindow:
            return Target(point: CGPoint(x: 100, y: 100), control: nil)
        case .insideField:
            return Target(point: centre(of: frame(of: controller.searchField.field)), control: nil)
        case .insidePanel:
            let panel = controller.searchField.driver.panel
            return Target(point: centre(of: panel.convert(panel.bounds, to: nil)), control: nil)
        }
    }

    /// The window delivers `down` by AppKit's steps: the view the content view's hit test reaches (the content runs
    /// under the title bar) takes the keyboard if it takes one. Returns that view.
    static func deliver(_ down: NSEvent, in window: NSWindow) -> NSView? {
        guard let hit = window.contentView?.hitTest(down.locationInWindow) else {
            return nil
        }
        if hit.acceptsFirstResponder, window.firstResponder !== hit {
            window.makeFirstResponder(hit)
        }
        return hit
    }

    /// Does what a click on `control` does, as its tracking does on release; false when there is no control.
    static func press(_ control: Control?, in open: OpenWindow) async -> Bool {
        switch control {
        case .button(let button):
            await open.scene.settled {
                button.sendAction(button.action, to: button.target)
            }
            return true
        case .row(let table, let row):
            await open.scene.settled {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            await open.scene.settle { open.session.shownRoom == open.rooms[1] }
            return true
        case nil:
            return false
        }
    }

    /// `view`'s frame in its window's coordinates.
    static func frame(of view: NSView) -> CGRect {
        view.convert(view.bounds, to: nil)
    }

    /// The middle of `rect`.
    static func centre(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}
