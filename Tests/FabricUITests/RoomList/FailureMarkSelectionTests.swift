import FabricUI
import Testing

/// A sidebar row's failed-delivery mark keeps the failure colour when the row is selected (C-400).
@MainActor
@Suite
struct FailureMarkSelectionTests {
    /// Not delivered is red on every row: the list's failure colour unselected, the selected pill's failure colour when
    /// selected, active or not; the other marks follow the selected text as before.
    @Test func notDeliveredKeepsTheFailureColourOnTheSelectedRow() {
        // Arrange
        let rows: [MarkRow] = [.unselected, .selected, .selectedInactive]

        // Act
        let failure = rows.map { RoomListRowView.markRole(.notDelivered, row: $0) }
        let degraded = rows.map { RoomListRowView.markRole(.degraded, row: $0) }

        // Assert
        #expect(failure == [.listFailure, .listFailureOnSelected, .listFailureOnSelected])
        #expect(degraded == [.listMeta, .listSelectedText, .listSelectedInactiveText])
    }
}
