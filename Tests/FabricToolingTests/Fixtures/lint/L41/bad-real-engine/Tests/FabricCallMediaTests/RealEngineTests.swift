import FabricCallMedia
import WebRTC

/// Builds engines and factories over the Mac's devices.
@MainActor
enum RealEngineTests {
    /// The app's engine.
    static func engine() -> WebRTCCallEngine { WebRTCCallEngine(configuration: .app, time: .system) }
    /// The app's configuration by name.
    static let configuration = CallMediaConfiguration.app
    /// The Mac's speakers and microphone.
    static func audio() -> CallMediaConfiguration { CallMediaConfiguration(captureAccess: .neverRequest, audio: .system) }
    /// The Mac's speakers by name.
    static func devices() -> CallAudioDevices { CallAudioDevices.system }
    /// A factory of its own, over WebRTC's default audio device module.
    static func factory() -> RTCPeerConnectionFactory { RTCPeerConnectionFactory() }
    /// Another, through its initialiser.
    static func another() -> RTCPeerConnectionFactory { RTCPeerConnectionFactory.init() }
}
