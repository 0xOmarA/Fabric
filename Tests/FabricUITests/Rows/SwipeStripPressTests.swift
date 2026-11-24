import AppKit
import FabricComponents
import FabricPresentation
import Testing

@testable import FabricUI

/// The owner's report 6 again (2026-11-23, row U1122S): a real click on a swipe action of a window that is not key
/// closed the strip and did nothing. The strip's mouse-down monitor decided whether a press landed on an action from
/// the event's window and location, and a press posted to a window that is not key came without its window, its
/// location in screen coordinates: the monitor missed the action and closed the strip under the click.
@MainActor
@Suite
struct SwipeStripPressTests {
    /// A press that comes without its window, located on the screen, counts as pressing the exposed action under it; one
    /// on the conversation's name beside the strip does not.
    @Test func aPressWithoutItsWindowStillLandsOnTheAction() throws {
        // Arrange
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 260, height: 28))
        let window = NSWindow(contentRect: CGRect(x: 200, y: 200, width: 260, height: 28), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = FlippedRowHost(frame: CGRect(x: 0, y: 0, width: 260, height: 28))
        window.contentView?.addSubview(row)
        row.configure(
            try SidebarSamples.item("Design review", access: .open), density: .compact, listSize: .medium, locale: Locale(identifier: "en_US"),
            time: "09:00", avatars: RecordingRoomAvatars())
        row.installSwipe(actions: [RowSwipe(.hideAlerts) {}, RowSwipe(.leave) {}], edge: .trailing) { _ in }
        row.revealSwipe(at: row.swipeWidth)
        window.contentView?.layoutSubtreeIfNeeded()
        let action = try #require(row.swipeActionsView?.buttons.first)
        let inWindow = action.convert(CGPoint(x: action.bounds.midX, y: action.bounds.midY), to: nil)
        let onScreen = window.convertPoint(toScreen: inWindow)
        let name = window.convertPoint(toScreen: row.convert(CGPoint(x: 40, y: 14), to: nil))

        // Act
        let onAction = SidebarRowSwipeController.pressesAction(try Self.press(at: onScreen, window: 0), on: row)
        let besideStrip = SidebarRowSwipeController.pressesAction(try Self.press(at: name, window: 0), on: row)
        window.close()

        // Assert
        #expect(onAction)
        #expect(!besideStrip)
    }

    /// A press is on an action when the window's hit is the action, or the table holding the row (as AppKit answers a
    /// first click from another app that Leave refuses, so the strip stays for the next click), and beside it when the
    /// hit is anything else over the strip or nothing.
    @Test func aPressAnsweredByTheRowsTableStillLandsOnTheAction() throws {
        // Arrange
        let table = NSTableView(frame: CGRect(x: 0, y: 0, width: 260, height: 28))
        let row = RoomListRowView(frame: CGRect(x: 0, y: 0, width: 260, height: 28))
        table.addSubview(row)
        row.configure(
            try SidebarSamples.item("Design review", access: .open), density: .compact, listSize: .medium, locale: Locale(identifier: "en_US"),
            time: "09:00", avatars: RecordingRoomAvatars())
        row.installSwipe(actions: [RowSwipe(.hideAlerts) {}, RowSwipe(.leave) {}], edge: .trailing) { _ in }
        row.revealSwipe(at: row.swipeWidth)
        let leave = try #require(row.swipeActionsView?.buttons.last)
        let otherTable = NSTableView(frame: .zero)
        let overlay = NSView(frame: .zero)

        // Act
        let byButton = SidebarRowSwipeController.landsOn(leave, of: row, hit: leave)
        let byTable = SidebarRowSwipeController.landsOn(leave, of: row, hit: table)
        let byAnotherTable = SidebarRowSwipeController.landsOn(leave, of: row, hit: otherTable)
        let byOverlay = SidebarRowSwipeController.landsOn(leave, of: row, hit: overlay)
        let byNothing = SidebarRowSwipeController.landsOn(leave, of: row, hit: nil)

        // Assert
        #expect(byButton && byTable)
        #expect(!byAnotherTable && !byOverlay && !byNothing)
    }

    /// A left mouse-down at `point`, in the window numbered `window`'s coordinates, or in screen coordinates for 0 (an
    /// event without a window).
    static func press(at point: CGPoint, window: Int) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
    }

    /// A content view drawn from the top, as the sidebar's list is.
    final class FlippedRowHost: NSView {
        /// Drawn from the top.
        override var isFlipped: Bool { true }
    }
}
