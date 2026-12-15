import AppKit
import FabricUI
import Testing

/// A message's sender line keeps what is drawn dimmed beside a name (`PersonAside`) whole: a name too long for the room
/// left to it is cut with an ellipsis, and a name that fits is unchanged.
struct SenderLineFitTests {
    /// Truncating either end preserves whole characters and measures the ellipsis with the visible text.
    @Test func longIdentityFitsAtEitherEnd() {
        // Arrange
        let font = RowLineStyle.sender.font
        let name = "🧑🏽‍💻 Alice " + String(repeating: "你好 e\u{301} ", count: 300) + " Lagos 🏳️‍🌈"
        let width: CGFloat = 142

        // Act
        let start = TimelineRowLines.fitted(name, font: font, width: width)
        let end = TimelineRowLines.fitted(name, font: font, width: width, keepsEnd: true)
        let narrow = TimelineRowLines.fitted(name, font: font, width: 1)

        // Assert
        #expect(start.hasPrefix("🧑🏽‍💻 Alice") && start.hasSuffix("…"))
        #expect(end.hasPrefix("…") && end.hasSuffix("Lagos 🏳️‍🌈"))
        #expect(TimelineRowLines.measure(start, font: font) <= width)
        #expect(TimelineRowLines.measure(end, font: font) <= width)
        #expect(narrow.isEmpty)
    }

    /// A long name at 200 pt ends with an ellipsis and fits; a short one is unchanged.
    @Test func aLongNameIsCutSoItsAsideStaysWhole() {
        // Arrange
        let font = RowLineStyle.sender.font
        let long = String(repeating: "Alice ", count: 20)
        let short = "Alice"

        // Act
        let cut = TimelineRowLines.fitted(long, font: font, width: 200)
        let kept = TimelineRowLines.fitted(short, font: font, width: 200)

        // Assert
        #expect(cut.hasSuffix("…"), "\(cut)")
        #expect(cut.hasPrefix("Alice"))
        #expect((cut as NSString).size(withAttributes: [.font: font]).width <= 201)
        #expect(kept == short)
    }
}
