import Foundation
import Testing
import enum FabricComponents.StandardRowGeometry

/// Measures the production geometry used by the mounted DM row and its table.
struct StandardRowGeometryTests {
    /// A change to the pitch or to the space under the final line fails at its measured count.
    @Test(arguments: [0, 1, 2])
    func pitchTracksDrawnPreviewLines(_ count: Int) {
        // Arrange
        let expected: [Int: CGFloat] = [0: 68, 1: 73, 2: 94]

        // Act
        let height = StandardRowGeometry.height(previewLines: count)

        // Assert
        #expect(height == expected[count])
    }

    /// Predicting a wrap near the line-break boundary can allocate a row too short for its text.
    @Test
    func textNearTheTrailingClearanceNeedsTheActualLineBreak() {
        // Arrange
        let rowWidth: CGFloat = 244
        let trailingInset: CGFloat = 16
        let sampleExtents: [CGFloat] = [160, 168, 176]

        // Act
        let width = StandardRowGeometry.previewWidth(rowWidth: rowWidth, trailingInset: trailingInset)
        let lineCounts = sampleExtents.map { StandardRowGeometry.previewLines(extent: $0, isEmpty: false, width: width) }

        // Assert
        #expect(width == 168)
        #expect(lineCounts == [1, nil, 2])
        #expect(StandardRowGeometry.previewLines(extent: 0, isEmpty: true, width: width) == 0)
    }
}
