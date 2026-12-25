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
    @Test func sharingFirstKeepsScreenAndCameraDistinct() async throws {
        let engine = WebRTCCallEngine(configuration: .standInFeed, time: ManualTimeSource().timeSource)
        let selection = engine.registerStandInScreen()
        let capture = CapturePlan(audio: .receiveOnly, video: .screen(selection))
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: capture))
        let screen = engine.screenPreview(for: session)
        if case .unavailable = try engine.localPreview(for: session) {} else {
            Issue.record("A screen was offered as the camera preview.")
        }
        try await engine.addVideo(session, AddedVideo(stream: LocalStream.userMediaID, source: .camera(.synthetic(.frameCounter))))
        let preview = try engine.localPreview(for: session)
        await engine.setMute(session, .camera, .muted)
        #expect(engine.screenPreview(for: session) === screen)
        await engine.setMute(session, .screen, .muted)
        #expect(engine.screenPreview(for: session) == nil)
        await engine.setMute(session, .camera, .unmuted)
        #expect(engine.screenPreview(for: session) == nil)
        try await engine.shareScreen(session, selection)
        #expect(engine.screenPreview(for: session) != nil)
        await engine.end(session)
        #expect(screen != nil && engine.screenPreview(for: session) == nil)
        guard case .frames(let camera) = preview else {
            Issue.record("The added camera has no preview.")
            return
        }
        #expect(camera !== screen)
    }

    /// Mistake: a synthetic camera gives no preview.
    @Test func aSyntheticCameraGivesTheSelfViewItsFrames() async throws {
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))))

        let preview = try engine.localPreview(for: session)
        await engine.end(session)

        guard case .frames = preview else {
            Issue.record("the synthetic camera gives no preview: \(preview)")
            return
        }
    }
}
