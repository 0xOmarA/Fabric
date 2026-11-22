import AppKit
import FabricStore
import FabricUI
import Testing

/// A press on a sidebar section header only folds the section: the open conversation stays selected (B-111).
@MainActor
@Suite
struct SidebarHeaderPressSelectionTests {
    /// The table's click tracking proposes the header on the press, the drag and the release; none of them moves the
    /// selection to a room of the folded section or back to the other one. Up and Down still step past a header.
    @Test func everyPointerEventOnAHeaderKeepsTheOpenConversation() throws {
        // Arrange
        let rows: [SidebarRow] = [
            .header(SidebarHeader(section: .favourites, collapsed: false, first: true, count: 1)),
            .room(try SidebarListTests.item("Sandbox", section: .favourites), in: .favourites),
            .header(SidebarHeader(section: .rooms, collapsed: false, first: false, count: 1)),
            .room(try SidebarListTests.item("Archive"), in: .rooms),
        ]
        let presses: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseUp, .otherMouseUp]
        let fromAbove = IndexSet(integer: 1)
        let fromBelow = IndexSet(integer: 3)
        let header = IndexSet(integer: 2)

        // Act
        let keptAbove = presses.map { RoomListViewController.selection(proposing: header, rows: rows, selected: fromAbove, during: $0) }
        let keptBelow = presses.map { RoomListViewController.selection(proposing: header, rows: rows, selected: fromBelow, during: $0) }
        let down = RoomListViewController.selection(proposing: header, rows: rows, selected: fromAbove, during: .keyDown)
        let up = RoomListViewController.selection(proposing: header, rows: rows, selected: fromBelow, during: .keyDown)

        // Assert
        #expect(keptAbove == Array(repeating: fromAbove, count: presses.count))
        #expect(keptBelow == Array(repeating: fromBelow, count: presses.count))
        #expect(down == fromBelow && up == fromAbove)
    }
}
