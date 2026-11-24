import FabricStrings
import Testing

@testable import FabricUI

/// While the animation choice follows the Mac, its line says what the Mac's setting does now and names it (C-397).
struct AccessibilityPaneLineTests {
    /// The Mac playing and keeping still each give their own line, both naming Auto-play animated images.
    @Test @MainActor func theSystemChoiceSaysWhatItDoesNow() {
        // Arrange
        let setting = "Auto-play animated images"

        // Act
        let plays = AccessibilityPane.systemLine(plays: true)
        let still = AccessibilityPane.systemLine(plays: false)

        // Assert
        #expect(plays == L10n.settingsAnimatedImagesSystemPlays() && still == L10n.settingsAnimatedImagesSystemStill())
        #expect(plays != still)
        #expect(plays.contains(setting) && still.contains(setting))
    }
}
