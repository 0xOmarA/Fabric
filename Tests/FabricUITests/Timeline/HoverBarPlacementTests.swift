import CoreGraphics
import Testing

@testable import FabricUI

/// The hover bar's vertical placement within the visible list.
@MainActor
struct HoverBarPlacementTests {
    /// The bar keeps its raised position where it fits and stays within both list edges.
    @Test func topOffsetStaysInsideTheList() {
        // Arrange
        /// The bar's usual rise above the row.
        let rise = FabricMetric[.hoverBarRise]
        /// How far the bar can move down before it meets the bottom of the list.
        let limit: CGFloat = 100
        /// Row tops above, near the top, in the middle, and near the bottom of the list.
        let rowTops: [CGFloat] = [-30, 4, 60, 135]

        // Act
        /// The bar positions for a clipped, near-top, middle, and near-bottom row top.
        let offsets = rowTops.map {
            TimelineViewController.hoverBarTopOffset(rowTopOffset: $0, rise: rise, maximumOffset: limit)
        }

        // Assert
        #expect(offsets == [8, 12, 42, 100])
    }
}
