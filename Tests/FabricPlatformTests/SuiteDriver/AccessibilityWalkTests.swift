import AppKit
import FabricPlatform
import Foundation
import Testing

/// The acceptance driver's in-app walk lists a table's rows as the outside driver does: all of them
/// (`accessibilityRows()`), not the row views a table reports among its children while they are on screen.
@Suite
@MainActor
struct AccessibilityWalkTests {
    /// A table whose children are one on-screen row and a column, and whose rows are three, gives the three rows.
    @Test func aTableGivesAllItsRowsNotTheChildrenOnScreen() throws {
        // Arrange
        let rows = (1...3).map { Self.element(role: .row, label: "Row \($0)") }
        let table = Self.element(role: .table, label: "Messages")
        table.setAccessibilityChildren([rows[0], Self.element(role: .column, label: "Column")])
        table.setAccessibilityRows(rows)

        // Act
        let children = try #require(AccessibilityElement(table)).children

        // Assert
        #expect(children.map(\.label) == ["Row 1", "Row 2", "Row 3"])
    }

    /// An accessibility element of `role` labelled `label`.
    static func element(role: NSAccessibility.Role, label: String) -> NSAccessibilityElement {
        NSAccessibilityElement.element(withRole: role, frame: .zero, label: label, parent: nil) as? NSAccessibilityElement ?? NSAccessibilityElement()
    }
}
