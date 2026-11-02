import AppKit
import FabricUI
import Foundation
import Testing

/// The tokens of DESIGN.md 2.2 to 2.10 (W14.1), compared with the spec tables read from DESIGN.md itself, so a value
/// changed on either side alone fails. The scale's steps run off the main actor; the comparison with the tables, which
/// builds fonts and symbol images, takes it.
@Suite
struct DesignTokenTests {
    /// Every text role of 2.2 has the table's size, weight, scaling, design and line limit; every spacing, radius and
    /// size token of 2.3 to 2.5 has the table's value and scaling; every colour role of 2.6 resolves to the table's
    /// value in all four appearances; every symbol of 2.8 is the table's and exists on this Mac; and the motion tokens
    /// of 2.10 have the table's durations and springs.
    @Test @MainActor func designTokensMatchTheSpecTables() throws {
        // Arrange
        let typography = try SpecTables.table(under: "### 2.2")
        let spacing = try SpecTables.table(under: "### 2.3")
        let radii = try SpecTables.table(under: "### 2.4")
        let sizes = try SpecTables.table(under: "### 2.5")
        let colours = try SpecTables.table(under: "### 2.6")
        let symbols = try SpecTables.table(under: "### 2.8")
        let motion = try SpecTables.table(under: "### 2.10")

        // Act
        let fontMismatches = TokenComparison.fonts(typography)
        let metricMismatches = TokenComparison.metrics(spacing: spacing, radii: radii, sizes: sizes)
        let colourMismatches = TokenComparison.colours(colours)
        let symbolMismatches = TokenComparison.symbols(symbols)
        let motionMismatches = TokenComparison.motion(motion)

        // Assert
        #expect(fontMismatches.isEmpty, "\(fontMismatches)")
        #expect(metricMismatches.isEmpty, "\(metricMismatches)")
        #expect(colourMismatches.isEmpty, "\(colourMismatches)")
        #expect(symbolMismatches.isEmpty, "\(symbolMismatches)")
        #expect(motionMismatches.isEmpty, "\(motionMismatches)")
    }

    /// D36: seven steps, the body sizes 10, 11, 12, 13, 16, 20 and 26 pt, the default the fourth (13 pt) with the same
    /// number of steps on either side, ⌘+ and ⌘− move one step and stop at the ends, and the factor reaches 2.0.
    @Test func transcriptScaleHasSevenStepsWithThirteenInTheMiddle() {
        // Arrange
        let steps = TranscriptScale.allCases

        // Act
        let sizes = steps.map(\.bodyPointSize)
        let defaultIndex = steps.firstIndex(of: .standard)
        let walkUp = sequence(first: TranscriptScale.size10) { $0.larger }.map(\.bodyPointSize)
        let walkDown = sequence(first: TranscriptScale.size26) { $0.smaller }.map(\.bodyPointSize)

        // Assert
        #expect(sizes == [10, 11, 12, 13, 16, 20, 26])
        #expect(defaultIndex == 3)
        #expect(steps.count - 1 - (defaultIndex ?? 0) == defaultIndex)
        #expect(TranscriptScale.standard.bodyPointSize == 13)
        #expect(walkUp == sizes)
        #expect(walkDown == sizes.reversed())
        #expect(TranscriptScale.size26.factor == 2)
        #expect(TranscriptScale.standard.factor == 1)
    }
}
