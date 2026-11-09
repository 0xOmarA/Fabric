import FabricCallMedia
import Testing

/// What L41 leaves alone: test engines, silent sounds, mentions in comments and strings, and names that only contain
/// the real ones.
@MainActor
struct SilentTests {
    /// A test engine on the system time source, over silent devices.
    @Test func engineIsSilent() {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: .system)
        let suite = CallMediaConfiguration(captureAccess: .syntheticMicrophone, audio: .silent)

        // Act
        let factory = engine.ensureFactory()

        // Assert
        #expect(suite.audio == .silent)
        #expect(factory.description.isEmpty == false)
    }

    // NSSound.beep(); AVPlayer(url:); RTCPeerConnectionFactory(); configuration: .app
    /// Doc comments name `AVCaptureDevice`, `SystemAlertSounds()` and `CallMediaConfiguration.app` too.
    static let note = "NSSound.beep() AVPlayer(url:) audio: .system UNUserNotificationCenter"
    /// Names that only contain the real ones.
    static func near(_ recorder: Recorder) {
        _ = recorder.myNSSoundCount; _ = recorder.isAVCaptureDeviceLike; recorder.makeAVPlayer(); _ = recorder.appConfiguration
        _ = SilentAlertSounds(); _ = recorder.configuration(app: true)
    }
}
