import AppKit
import FabricComponents
import Testing

@testable import FabricUI

/// A sheet's one-line field draws on the field editor's line, which the box centres (C-436); a field of several lines
/// keeps AppKit's wrapping cell.
@MainActor
struct FormTextBoxLineTests {
    /// The ban question's Reason box has the line cell; a three-line topic box does not.
    @Test func aOneLineBoxDrawsOnTheEditorsLine() {
        // Arrange
        let reason = FormTextBox(placeholder: "Reason (optional)")
        let topic = FormTextBox(placeholder: "Topic", lines: 3)

        // Act
        let reasonCell = reason.field.cell
        let topicCell = topic.field.cell

        // Assert
        #expect(reasonCell is SetupLineTextCell, "\(String(describing: reasonCell))")
        #expect(!(topicCell is SetupLineTextCell), "\(String(describing: topicCell))")
    }
}
