import AppKit
import FabricComponents
import Testing

/// A long selected filter keeps its disclosure at either trailing edge.
@MainActor
struct SearchFilterChipGalleryTests {
    /// The 352-point column gives the disclosure its full 9 points and 10 points of end padding.
    @Test(arguments: [false, true])
    func aClampedFilterKeepsItsDisclosure(rightToLeft: Bool) throws {
        // Arrange
        let face = SearchFilterChipFace(
            metrics: .init(inset: 10, symbol: 13, symbolGap: 6, mark: 9, disclosureGap: 5, removalGap: 6, radius: 6, stroke: 1),
            font: .systemFont(ofSize: 13, weight: .semibold))
        let fullName = String(repeating: "Long selected conversation ", count: 6)
        let chip = CGRect(x: 96, y: 0, width: 352, height: 28)

        // Act
        let slots = face.slots(words: fullName, end: .disclosure, in: chip, rightToLeft: rightToLeft)
        let mark = try #require(slots.mark)

        // Assert
        #expect(face.width(words: fullName, end: .disclosure) > chip.width)
        #expect(mark.width == 9)
        #expect(rightToLeft ? mark.minX - chip.minX == 10 : chip.maxX - mark.maxX == 10)
        #expect(rightToLeft ? slots.words.minX - mark.maxX == 5 : mark.minX - slots.words.maxX == 5)
        #expect(chip.contains(slots.words))
    }
}
