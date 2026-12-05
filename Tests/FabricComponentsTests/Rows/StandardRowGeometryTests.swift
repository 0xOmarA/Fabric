import Foundation
import Testing
import enum FabricComponents.StandardRowGeometry

/// Measures the production geometry used by the mounted DM row and its table.
struct StandardRowGeometryTests {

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
