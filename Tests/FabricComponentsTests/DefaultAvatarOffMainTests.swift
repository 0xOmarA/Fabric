import AppKit
import FabricComponents
import Testing

/// AppKit may draw an image's contents off the main thread: Core Animation draws a layer's image on its own commit
/// thread. A default avatar's picture draws there instead of stopping the process on a main-actor check (the design
/// suite's calls shard stopped that way on 2026-11-23).
@MainActor
struct DefaultAvatarOffMainTests {
    /// Fails if drawing a default avatar's image on a background thread stops the process or draws nothing.
    @Test func aDefaultAvatarDrawsOffTheMainThread() async throws {
        // Arrange
        let image = DefaultAvatarRenderer.image(DefaultAvatarPalette.pairs[6], side: 36)

        // Act
        let drawn = await Task.detached {
            (image.tiffRepresentation?.count ?? 0) > 0
        }.value

        // Assert
        #expect(drawn)
    }
}
