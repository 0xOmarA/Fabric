import AppKit
import FabricUI
import Testing

/// A message's sender line keeps the user ID after a look-alike name whole (hostile-input A8): a name too long for
/// the line is cut before the ID, never the ID; a name without the ID is left to the line's own truncation.
struct SenderLineFitTests {
    /// A long disambiguated name at 200 pt ends with the whole ID after an ellipsis and fits; a short one and a long name
    /// without the ID are unchanged.
    @Test func aLongLookAlikeNameIsCutBeforeItsID() {
        // Arrange
        let font = RowLineStyle.sender.font
        let long = String(repeating: "Alice ", count: 20) + "(@mallory:evil.org)"
        let short = "Alice (@mallory:evil.org)"
        let alone = String(repeating: "Alice ", count: 20)

        // Act
        let cut = TimelineRowLines.fitted(long, user: "@mallory:evil.org", font: font, width: 200)
        let kept = TimelineRowLines.fitted(short, user: "@mallory:evil.org", font: font, width: 400)
        let untouched = TimelineRowLines.fitted(alone, user: "@mallory:evil.org", font: font, width: 200)

        // Assert
        #expect(cut.hasSuffix("… (@mallory:evil.org)"), "\(cut)")
        #expect(cut.hasPrefix("Alice"))
        #expect((cut as NSString).size(withAttributes: [.font: font]).width <= 201)
        #expect(kept == short)
        #expect(untouched == alone)
    }
}
