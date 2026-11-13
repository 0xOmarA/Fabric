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
        let table = Probe(role: .table, label: "Messages")
        table.shownChildren = [rows[0], Self.element(role: .column, label: "Column")]
        table.allRows = rows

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

/// A table element whose children and rows the test sets.
@MainActor
private final class Probe: NSAccessibilityElement {
    /// The children it reports, as a table reports the rows on screen.
    var shownChildren: [Any] = []
    /// All its rows.
    var allRows: [Any] = []

    /// A probe of `role` labelled `label`.
    init(role: NSAccessibility.Role, label: String) {
        super.init()
        setAccessibilityRole(role)
        setAccessibilityLabel(label)
        setAccessibilityElement(true)
    }

    /// The children on screen.
    override func accessibilityChildren() -> [Any]? { shownChildren }

    /// All rows.
    override func accessibilityRows() -> [Any]? { allRows }
}
