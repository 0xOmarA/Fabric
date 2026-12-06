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

    /// Slack's DMs rows (audit/dms-history): 74 pt with one preview line, 96.5 with two, at most two, and a further
    /// 22.5 pt for each further line the name wraps onto; with no preview the 68 pt row grows by its name's lines too.
    @Test
    func rowsGrowByTheirNameAndPreviewLines() {
        // Act
        let heights = [(1, 1), (2, 1), (5, 1), (1, 2), (2, 3), (0, 1), (0, 2)].map {
            StandardRowGeometry.height(previewLines: $0.0, nameLines: $0.1)
        }

        // Assert
        #expect(heights == [74, 96.5, 96.5, 96.5, 141.5, 68, 90.5])
    }
}
