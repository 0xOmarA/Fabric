import Foundation
import Testing

@testable import FabricUI

/// Cancelling the file chooser of Import or Export Keys keeps the file already chosen (C-237).
@MainActor
struct KeyFileChoiceTests {
    /// A new choice replaces the file, a cancelled chooser keeps it, and with nothing chosen yet a cancel leaves none.
    @Test func cancellingTheChooserKeepsTheChosenFile() {
        // Arrange
        let first = URL(filePath: "/exports/fabric-room-keys.txt")
        let second = URL(filePath: "/exports/other-keys.txt")

        // Act
        let replaced = SecurityInputSheetView.file(after: second, keeping: first)
        let kept = SecurityInputSheetView.file(after: nil, keeping: first)
        let none = SecurityInputSheetView.file(after: nil, keeping: nil)

        // Assert
        #expect(replaced == second)
        #expect(kept == first)
        #expect(none == nil)
    }
}
