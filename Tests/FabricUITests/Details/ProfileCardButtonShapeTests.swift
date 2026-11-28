import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// The profile card's two actions share one shape: the filled Message and the outlined View Profile beside it are both
/// rounded at the card's compact radius (N28M-15: Message was drawn with square corners beside the rounded View Profile).
@MainActor
struct ProfileCardButtonShapeTests {
    /// Mistake: the filled action takes the radius only an outlined one gets.
    @Test func messageAndViewProfileAreRoundedAlike() {
        // Arrange
        _ = NSApplication.shared

        // Act
        let message = ProfileCardButton(title: "Message", glyph: nil, command: .message, primary: true)
        let profile = ProfileCardButton(title: "View Profile", glyph: nil, command: .viewProfile)

        // Assert
        #expect(message.layer?.cornerRadius == PillActionMetrics.compactRadius)
        #expect(profile.layer?.cornerRadius == PillActionMetrics.compactRadius)
    }
}
