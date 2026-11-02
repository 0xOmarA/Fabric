internal import FabricCallMedia
internal import FabricCore
internal import FabricUI
internal import FabricVoIP
internal import Foundation
internal import os

/// The suite self-tests the app role runs instead of the UI (backbone 1.4.1 "Test-suite arguments"), only in a bundle
/// assembled for a test suite.
///
/// `webrtc` is ES-S2 of ES 4.3: it creates the `RTCPeerConnectionFactory` and a peer connection with receive-only
/// audio, makes an offer and ends the session, which proves that `Contents/Frameworks/WebRTC.framework` is found
/// through the executable's rpath and loads under the bundle's signature. It never opens a capture device
/// (`CaptureAccessPolicy.neverRequest`), so it shows no permission prompt. `media` (CR-W12-88) decodes the bundled ring
/// sound through AVFoundation and starts it in an `AVPlayer` at volume zero, which proves that media playback loads
/// under the hardened runtime. AA-P5's main-executable leg and `bundledAppIsHardenedAndCallsStillWork` run both.
///
/// The call engine is main-actor isolated, so a self-test runs on a thread of its own, bounded by `bound`, while the
/// main thread serves the main queue; blocking the main thread for it, as the role once did, deadlocked every run.
///
/// ```swift
/// if let selfTest = SelfTest(options.selfTest) { selfTest.runAndExit(recording: recording) }
/// ```
enum SelfTest: Sendable {
    /// ES-S2.
    case webrtc
    /// Media playback.
    case media

    /// How long a self-test may take before the process exits with `EXIT_FAILURE`.
    static let bound: Duration = .seconds(30)

    /// The self-test `choice` names, if any.
    nonisolated init?(_ choice: SelfTestChoice) {
        switch choice {
        case .none: return nil
        case .webrtc: self = .webrtc
        case .media: self = .media
        }
    }

    /// Runs the self-test on a thread of its own and serves the main queue until it exits the process with its
    /// status.
    func runAndExit(recording: any LaunchRecording) -> Never {
        let test = self
        Thread.detachNewThread {
            exit(BlockingWait.value(within: Self.bound, orElse: EXIT_FAILURE) { await test.run(recording: recording) })
        }
        dispatchMain()
    }

    /// Runs the self-test; returns the process's exit status.
    func run(recording: any LaunchRecording) async -> Int32 {
        switch self {
        case .webrtc: await Self.webrtc(recording: recording)
        case .media: await Self.media(recording: recording, sound: Bundle.main.url(forResource: "fabric-ring", withExtension: "caf", subdirectory: "Sounds"))
        }
    }

    /// Runs the WebRTC self-test; returns the process's exit status.
    static func webrtc(recording: any LaunchRecording) async -> Int32 {
        let engine = WebRTCCallEngine(configuration: CallMediaConfiguration(captureAccess: .neverRequest), time: .system)
        do {
            let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .none)))
            _ = try await engine.makeOffer(session, .none)
            await engine.end(session)
        } catch {
            return failed("the WebRTC self-test failed", String(describing: error), recording: recording)
        }
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }

    /// Runs the media self-test on `sound`, the bundle's ring sound; returns the process's exit status.
    static func media(recording: any LaunchRecording, sound: URL?) async -> Int32 {
        guard let sound else {
            return failed("the media self-test failed", "the bundle has no Sounds/fabric-ring.caf", recording: recording)
        }
        if case .failed(let failure) = await MediaPlaybackCheck.decode(sound) {
            return failed("the media self-test could not decode the ring sound", String(describing: failure), recording: recording)
        }
        if case .refused(let reason) = MediaPlaybackCheck.startPlaying(sound) {
            return failed("the media self-test could not start the ring sound", reason, recording: recording)
        }
        recording.record(.selfTest(.passed))
        return EXIT_SUCCESS
    }

    /// Logs and records a failure; returns `EXIT_FAILURE`.
    private static func failed(_ message: String, _ reason: String, recording: any LaunchRecording) -> Int32 {
        Log.voip.error("\(message, privacy: .public): \(reason, privacy: .public)")
        recording.record(.selfTest(.failed(reason)))
        return EXIT_FAILURE
    }
}
