import CoreGraphics
import Testing

@testable import FabricUI

/// The hover bar's vertical placement within the visible list.
@MainActor
struct HoverBarPlacementTests {
    /// The bar keeps its raised position where it fits and stays within both list edges.
    /// The row tops start above the list, near its top, in the middle, and below the bar's bottom limit.
    @Test func topOffsetStaysInsideTheList() {
        // Arrange
        let rise = FabricMetric[.hoverBarRise]
        let maximumOffset: CGFloat = 100
        let rowTops: [CGFloat] = [-30, 4, 17.9, 18, 60, 135]

        // Act
        let offsets = rowTops.map {
            TimelineViewController.hoverBarTopOffset(rowTopOffset: $0, rise: rise, maximumOffset: maximumOffset)
        }

        // Assert
        #expect(offsets == [0, 0, 0, 0, 42, 100])
    }
}
