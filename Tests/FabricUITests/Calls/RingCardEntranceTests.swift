import AppKit
import FabricComponents
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// A new ring card's entrance (C-295): it starts transparent and below its place, then fades in and rises to it, and a
/// second placement only moves it; it is never ordered on screen here (`SurfaceDisplay.rehearsed`). Fails if the card
/// takes its final frame and full alpha at once.
@MainActor
struct RingCardEntranceTests {
    /// The card's alpha and height at the start of its entrance, and its place.
    @Test func aNewRingCardStartsTransparentBelowItsPlace() {
        // Arrange
        let mirror = RingMirrorPanel(
            content: RingMirrorContent(CallFacts.test(.incoming, session: nil)), name: UserText("Alice"), face: .person("@alice:example.org")
        ) { _ in }
        let place = CGPoint(x: 400, y: 300)
        mirror.panel.setFrameOrigin(place)
        let offset = RingInvitationMetrics.entryOffset(reducingMotion: DisplayOptions.reading(.shared).motion == .reduced)

        // Act
        mirror.present(.rehearsed)
        let alpha = mirror.panel.alphaValue
        let start = mirror.panel.frame.origin

        // Assert
        #expect(alpha < 1, "the card starts at alpha \(alpha)")
        #expect(start.y == place.y + offset, "the card starts at \(start), its place \(place), offset \(offset)")
        #expect(!mirror.panel.isVisible)
    }
}
