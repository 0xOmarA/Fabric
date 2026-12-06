import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricTextLayout

/// The runs a line reports for the inventory name whole characters, so an emoji outside the basic plane is listed.
struct DrawnRunTests {
    @Test func emojiRunsCarryTheirWholeSequences() throws {
        // Arrange
        let sequences = ["\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", "\u{1F44D}\u{1F3FD}", "\u{1F1F8}\u{1F1E6}",
                         "\u{2764}\u{FE0F}\u{200D}\u{1F525}"]
        let request = try LayoutFixtures.request(html: "Emoji: " + sequences.joined(separator: " "), width: 800)
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Act
        let runs = prepared.lines.flatMap { $0.drawnRuns(in: prepared) }

        // Assert
        #expect(runs.filter { $0.fontName == "AppleColorEmoji" }.map(\.text) == sequences)
    }
}
