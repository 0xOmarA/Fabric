import AppKit
@testable import FabricUI
import Testing

/// A real press highlights a call button through the cell's drawing path, `highlight(_:withFrame:in:)`, without its
/// highlighted setter (B-9: the lander's scratch test saw the cell held, released and held again with 0 reports, so the
/// pressed fill never changed on a real press). The drawing path is called directly: AppKit's tracking loop must not run
/// in the shared test process.
@MainActor
struct CallPressDrawingPathTests {
    /// Mistake: the button hears only the setter, so a press AppKit draws through the cell changes nothing.
    @Test func aPressDrawnThroughTheCellReachesTheButton() throws {
        // Arrange
        _ = NSApplication.shared
        let button = CallPressableButton(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        let cell = try #require(button.cell as? CallPressableCell)
        var heard: [Bool] = []
        button.onPressedChange = { heard.append(button.isPressed) }

        // Act
        cell.highlight(true, withFrame: button.bounds, in: button)
        cell.highlight(true, withFrame: button.bounds, in: button)
        cell.highlight(false, withFrame: button.bounds, in: button)
        cell.isHighlighted = false

        // Assert
        #expect(heard == [true, false], "each change heard once, whichever path made it: \(heard)")
    }
}
