@testable import FabricCallMedia
import FabricCore
import FabricTestTime
import FabricVoIP
import Testing

/// A session whose camera video is synthetic (a test copy's stand-in camera) offers the self view a preview of the
/// frames it sends, as a camera's session does (A76: the stand-in sent video, the camera control said so, yet the self
/// tile showed the avatar, because only a camera's capture session gave a preview).
@MainActor
@Suite struct SyntheticPreviewTests {
    /// Mistake: a synthetic camera gives no preview.
    @Test func aSyntheticCameraGivesTheSelfViewItsFrames() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))))

        // Act
        let preview = try engine.localPreview(for: session)
        await engine.end(session)

        // Assert
        guard case .frames = preview else {
            Issue.record("the synthetic camera gives no preview: \(preview)")
            return
        }
    }
}
