import FabricUI
import Testing

/// The offline render plays to no device.
struct PlaybackTests {
    /// The ring renders.
    @Test func ringRenders() async {
        // Arrange
        let file = URL(filePath: "/ring.caf")

        // Act
        let start = await MediaPlaybackCheck.play(file)

        // Assert
        guard case .played(_, let peak) = start else {
            Issue.record("not played: \(start)")
            return
        }
        #expect(peak > 0)
    }
}
