import AppKit
import FabricUI
import Testing

/// A list or quote applied to a selection of several lines marks every selected line, the empty ones included, as
/// Slack's composer does (audit G50, G51).
@MainActor
struct ComposerSelectionBlocksTests {
    /// Three lines, the middle one empty, all selected.
    private static func threeLinesSelected() -> ComposerKeyboard {
        let keyboard = ComposerKeyboard()
        keyboard.type("first line\n\nthird line")
        keyboard.select(NSRange(location: 0, length: (keyboard.view.string as NSString).length))
        return keyboard
    }

    @Test func bulletedListMarksEverySelectedLine() {
        // Arrange
        let keyboard = Self.threeLinesSelected()
        defer { keyboard.close() }

        // Act
        keyboard.view.applyFormat(.bulletedList, sender: nil)

        // Assert
        #expect(keyboard.markers.count == 3)
        #expect(keyboard.sent.html == "<ul><li>first line</li><li></li><li>third line</li></ul>")
    }

    @Test func numberedListNumbersEverySelectedLine() {
        // Arrange
        let keyboard = Self.threeLinesSelected()
        defer { keyboard.close() }

        // Act
        keyboard.view.applyFormat(.numberedList, sender: nil)

        // Assert
        #expect(keyboard.markers == ["1.", "2.", "3."])
    }

    @Test func quoteBarsEverySelectedLine() {
        // Arrange
        let keyboard = Self.threeLinesSelected()
        defer { keyboard.close() }

        // Act
        keyboard.view.applyFormat(.quote, sender: nil)

        // Assert
        let bars = keyboard.marks.filter { $0.kind == .quoteBar }
        #expect(bars.count == 1)
        #expect(keyboard.sent.html == "<blockquote>first line<br><br>third line</blockquote>")
    }
}
