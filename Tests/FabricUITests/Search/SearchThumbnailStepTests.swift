import CoreGraphics
import FabricAPI
import FabricCore
import FabricMedia
import Testing

@testable import FabricUI

/// What a search tile does with its thumbnail's states (`SearchThumbnailStep`, which the results' tiles and the search
/// field's recent photos both follow): a passing failure keeps the subscription, so the repository tries the thumbnail
/// again at its backoff or after the network comes back; only a failure the person must undo lets it go. Before the
/// fix both tiles left the subscription at the first failure of any kind, so the repository never retried it and the
/// tile stayed blank until a new search.
@MainActor
struct SearchThumbnailStepTests {
    /// A 503 to be tried again at a later instant, and no network to be tried again after a network change, both keep
    /// the subscription.
    @Test func aPassingFailureKeepsFollowing() {
        // Arrange
        let atInstant = MediaFetchState.failed(.network(.serverUnavailable(status: 503)), .at(ClockReading(sinceOrigin: .seconds(4))))
        let afterNetwork = MediaFetchState.failed(.network(.connectivity(.noPath)), .afterNetworkChange)

        // Act
        let steps = [atInstant, afterNetwork].map(SearchThumbnailStep.after)

        // Assert
        #expect(steps.allSatisfy { if case .keepFollowing = $0 { true } else { false } })
    }

    /// A thumbnail too large to load on its own waits for the person: the subscription is let go.
    @Test func aFailureOnlyThePersonCanUndoStops() {
        // Arrange
        let tooLarge = MediaFetchState.failed(.tooLarge, .onUserAction)

        // Act
        let step = SearchThumbnailStep.after(tooLarge)

        // Assert
        #expect({ if case .stop = step { true } else { false } }())
    }

    /// A decoded still is shown.
    @Test func aDecodedStillShows() throws {
        // Arrange
        let image = try RoomListAvatarTests.image()
        let decoded = try #require(DecodedImage(image: image))

        // Act
        let step = SearchThumbnailStep.after(.ready(.still(decoded)))

        // Assert
        guard case .show(let shown) = step else {
            Issue.record("a decoded still was not shown: \(step)")
            return
        }
        #expect(shown.width == image.width)
    }
}
