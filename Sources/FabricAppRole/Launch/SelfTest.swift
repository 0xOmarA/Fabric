internal import FabricCallMedia
internal import FabricCore
internal import FabricVoIP
internal import os

/// The suite self-tests the app role runs instead of the UI (backbone 1.4.1 "Test-suite arguments"), only in a bundle
/// assembled for a test suite.
///
/// `webrtc` is ES-S2 of ES 4.3: it creates the `RTCPeerConnectionFactory` and a peer connection with receive-only
/// audio, makes an offer and ends the session, which proves that `Contents/Frameworks/WebRTC.framework` is found
/// through the executable's rpath and loads under the bundle's signature. It never opens a capture device
/// (`CaptureAccessPolicy.neverRequest`), so it shows no permission prompt.
///
/// ```swift
/// if case .webrtc = options.selfTest { exit(await SelfTest.webrtc(recording: recording, time: time)) }
/// ```
enum SelfTest {
    /// Runs the WebRTC self-test on the role's clocks `time`; returns the process's exit status.
    static func webrtc(recording: any LaunchRecording, time: TimeSource) async -> Int32 {
        let engine = WebRTCCallEngine(configuration: CallMediaConfiguration(captureAccess: .neverRequest), time: time)
        do {
            let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .none)))
            _ = try await engine.makeOffer(session, .none)
            await engine.end(session)
        } catch {
            Log.voip.error("the WebRTC self-test failed: \(String(describing: error), privacy: .public)")
            recording.record(.selfTest(.failed(String(describing: error))))
            return EXIT_FAILURE
        }
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }
}
