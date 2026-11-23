import AppKit
import FabricUI
import Testing

/// A message's sender line keeps what is drawn dimmed beside a name (`PersonAside`) whole: a name too long for the room
/// left to it is cut with an ellipsis, and a name that fits is unchanged.
struct SenderLineFitTests {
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
