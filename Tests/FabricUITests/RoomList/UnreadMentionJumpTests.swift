import AppKit
import FabricComponents
import FabricUI
import Testing

/// The unread mentions capsule's jump shows the whole destination row above the capsule (B-107).
@MainActor
@Suite
struct UnreadMentionJumpTests {
    /// Jumping down to a row far below the viewport leaves the row's foot above the capsule's 30 pt and its 8 pt gap
    /// to the list's foot, where a plain scroll to the row would put it under the capsule.
    @Test func aJumpDownLandsAboveTheCapsule() throws {
        // Arrange
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 300))
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 240, height: 0))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rows")))
        table.headerView = nil
        table.rowHeight = 28
        table.intercellSpacing = .zero
        let rows = RowCount(40)
        table.dataSource = rows
        scroll.documentView = table
        table.reloadData()
        table.sizeToFit()
        let clearance: CGFloat = 30 + UnreadMentionsCapsule.bottomGap
        let target = 30

        // Act
        table.scrollToVisible(RoomListViewController.revealRect(ofRow: table.rect(ofRow: target), clearing: clearance))
        let visible = scroll.contentView.documentVisibleRect
        let row = table.rect(ofRow: target)
        withExtendedLifetime(rows) {}

        // Assert
        #expect(visible.contains(row))
        #expect(row.maxY <= visible.maxY - clearance + 0.5)
    }

    /// A table of `count` empty rows.
    private final class RowCount: NSObject, NSTableViewDataSource {
        /// The number of rows.
        private let count: Int

        /// A table of `count` rows.
        init(_ count: Int) { self.count = count }

        /// The rows.
        func numberOfRows(in tableView: NSTableView) -> Int { count }
    }
}
