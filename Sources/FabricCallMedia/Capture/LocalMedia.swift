package import AVFoundation
package import QuartzCore
internal import FabricCore
internal import FabricVoIP
internal import os
internal import ScreenCaptureKit
internal import WebRTC

/// The local tracks of one media session and the capture that feeds them (ES 1.6.5, 1.6.6).
///
/// Built from a plan the `CaptureAuthorizer` already resolved. Receive-only audio and no video create no track
/// at all: the engine adds a receive-only audio transceiver when it makes an offer, and a remote offer's
/// sections without a local track are answered `recvonly` by WebRTC itself, so answering a video call never
/// needs a camera (V7) and no automated call ever opens the microphone (E5). Sending tracks are added with
/// `addTrack`, so a remote offer's sections reuse them, all in the one stream the plan describes
/// (`CapturePlan.stream`: `m.usermedia`, or `m.screenshare` with the microphone's audio for a call placed by
/// sharing). A video track added during the call (Turn On Camera, a share started during the call) is kept beside
/// them with the sender it was added with, until `removeAdded(_:)` or `stop()`. `stop()` stops every capture and is the
/// only release.
@MainActor
final class LocalMedia {
    let audio: LocalAudio
    let video: LocalVideo
    /// Video tracks added during the call, in the order they were added.
    private(set) var added: [AddedTrack] = []

    /// Tracks already started.
    private init(audio: LocalAudio, video: LocalVideo) {
        self.audio = audio
        self.video = video
    }

    /// Creates the tracks of `plan` and starts their capture, synthetic frames timed on `time`; a capture that fails to
    /// start throws, with every capture already started stopped again.
    static func start(
        _ plan: CapturePlan, factory: RTCPeerConnectionFactory, screen: (ScreenShareSelection) -> SCContentFilter?,
        sharing: ScreenSharingActivity, report: @escaping @Sendable (BridgeEvent) -> Void, time: TimeSource
    ) async throws(CallMediaFailure) -> LocalMedia {
        let audio: LocalAudio =
            switch plan.audio {
            case .receiveOnly: .receiveOnly
            case .microphone:
                .microphone(
                    factory.audioTrack(
                        with: factory.audioSource(with: Self.audioConstraints),
                        trackId: "fabric-audio"))
            }
        let video = try await startVideo(
            plan.video, factory: factory, screen: screen, sharing: sharing, report: report, time: time, trackSuffix: "")
        return LocalMedia(audio: audio, video: video)
    }

    /// VoiceProcessingIO already processes microphone audio. The silent device supplies a steady reference tone
    /// for the peer to measure, which noise suppression would filter out.
    private static var audioConstraints: RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: [
            "googEchoCancellation": "false",
            "googAutoGainControl": "false",
            "googNoiseSuppression": "false",
            "googHighpassFilter": "false",
        ], optionalConstraints: nil)
    }

    /// Starts the capture of one video source and creates its track; `trackSuffix` keeps an added track's ID apart
    /// from the call's own.
    static func startVideo(
        _ capture: VideoCapture, factory: RTCPeerConnectionFactory, screen: (ScreenShareSelection) -> SCContentFilter?,
        sharing: ScreenSharingActivity, report: @escaping @Sendable (BridgeEvent) -> Void, time: TimeSource, trackSuffix: String
    ) async throws(CallMediaFailure) -> LocalVideo {
        switch capture {
        case .none:
            return .none
        case .synthetic(let pattern):
            let source = factory.videoSource()
            let synthetic = SyntheticCapture(source: source, time: time, pattern: pattern)
            synthetic.start()
            return .synthetic(synthetic, factory.videoTrack(with: source, trackId: "fabric-video" + trackSuffix))
        case .camera(let choice):
            let source = factory.videoSource()
            let camera = CameraCapture(source: source, choice: choice, report: report)
            try await camera.start()
            return .camera(camera, factory.videoTrack(with: source, trackId: "fabric-video" + trackSuffix))
        case .screen(let selection):
            guard let filter = screen(selection) else {
                throw .noDevice(.screen)
            }
            let source = factory.videoSource(forScreenCast: true)
            let capturer = ScreenShareCapturer(filter: filter, source: source, sharing: sharing, report: report)
            try await capturer.start()
            return .screen(capturer, factory.videoTrack(with: source, trackId: "fabric-screen" + trackSuffix))
        }
    }

    /// Keeps a track added during the call with its sender.
    func keep(_ track: AddedTrack) {
        added.append(track)
    }

    /// Removes and returns the tracks added to `stream`.
    func removeAdded(_ stream: MediaStreamID) -> [AddedTrack] {
        let removed = added.filter { $0.stream == stream }
        added.removeAll { $0.stream == stream }
        return removed
    }

    /// The sending audio track, if any.
    var audioTrack: RTCAudioTrack? {
        switch audio {
        case .microphone(let track): track
        case .receiveOnly: nil
        }
    }

    /// The sending video track, if any.
    var videoTrack: RTCVideoTrack? {
        switch video {
        case .none: nil
        case .synthetic(_, let track), .camera(_, let track), .screen(_, let track): track
        }
    }

    /// The device a failure of the video side is about (synthetic frames count as the camera they stand in for).
    var videoKind: CaptureKind {
        switch video {
        case .screen: .screen
        case .none, .synthetic, .camera: .camera
        }
    }

    /// How many captures are producing media now, added tracks included.
    var activeCaptures: Int {
        let audioRunning: Bool =
            switch audio {
            case .receiveOnly: false
            case .microphone(let track): track.isEnabled
            }
        let videos = [video] + added.map(\.video)
        return videos.filter(\.isRunning).count + (audioRunning ? 1 : 0)
    }

    /// The camera's capture session for the local preview, when the call's video or an added track comes from a
    /// camera, or the synthetic camera's layer of its frames.
    var preview: LocalPreview {
        for candidate in [video] + added.map(\.video) {
            switch candidate {
            case .camera(let capture, _): return .camera(capture.previewSession)
            case .synthetic(let capture, _) where capture.pattern == .frameCounter: return .frames(capture.previewLayer)
            case .none, .screen, .synthetic: continue
            }
        }
        return .unavailable
    }

    /// The shared window has a separate preview, even if the camera was added later.
    var screenPreview: CALayer? {
        for candidate in [video] + added.map(\.video) {
            switch candidate {
            case .screen(let capture, let track) where track.isEnabled: return capture.previewLayer()
            case .synthetic(let capture, let track) where capture.pattern == .sharedScreen && track.isEnabled: return capture.previewLayer
            case .none, .screen, .camera, .synthetic: continue
            }
        }
        return nil
    }

    /// Mutes or unmutes a local track; a track the session does not send is left alone.
    ///
    /// The camera's mute disables the camera (or synthetic) track. The screen's mute is Stop Sharing in a call
    /// placed by sharing: the track is disabled and the screen capture stops at once (CR-W14-17 (1): only
    /// `video_muted` changes, never the SDP). Unmuting the screen does nothing: sharing starts again only through
    /// `share(_:)`, whose failure the caller hears of.
    func setMute(_ track: LocalTrackKind, _ state: MuteState) async {
        if case .microphone = track {
            audioTrack?.isEnabled = state == .unmuted
            return
        }
        for candidate in [video] + added.map(\.video) {
            await Self.setMute(track, state, of: candidate)
        }
    }

    /// Mutes or unmutes `track` when `video` is it: the camera's (or synthetic) track is disabled; the screen's is
    /// disabled and its capture stopped, and never unmuted here.
    private static func setMute(_ track: LocalTrackKind, _ state: MuteState, of video: LocalVideo) async {
        switch (track, video) {
        case (.camera, .camera(_, let videoTrack)):
            videoTrack.isEnabled = state == .unmuted
        case (.camera, .synthetic(let capture, let videoTrack)):
            if capture.pattern == .frameCounter { videoTrack.isEnabled = state == .unmuted }
        case (.screen, .synthetic(let capture, let videoTrack)):
            if capture.pattern == .sharedScreen, state == .muted {
                videoTrack.isEnabled = false
                capture.stop()
            }
        case (.screen, .screen(let capture, let videoTrack)):
            switch state {
            case .muted:
                videoTrack.isEnabled = false
                await capture.stop()
            case .unmuted:
                return
            }
        case (.microphone, _), (.camera, .none), (.camera, .screen), (.screen, .none), (.screen, .camera):
            return
        }
    }

    /// Shares `filter` in the screen track of a call placed by sharing: the track is silent while the capture
    /// switches to the new content, and sends again once it runs; a failure leaves it silent and the capture
    /// stopped. A session that captures no screen has no such track (`noDevice(.screen)`).
    func share(_ filter: SCContentFilter) async throws(CallMediaFailure) {
        guard case .screen(let capture, let track) = video else {
            throw .noDevice(.screen)
        }
        track.isEnabled = false
        try await capture.share(filter)
        track.isEnabled = true
    }

    /// Stops every capture, added tracks included, and disables the tracks.
    func stop() async {
        audioTrack?.isEnabled = false
        await video.stop()
        for track in added {
            await track.video.stop()
        }
        added = []
    }
}

/// A video track added during the call, with the stream it joined and the sender it was added with.
@MainActor
struct AddedTrack {
    /// The stream (`a=msid`).
    let stream: MediaStreamID
    /// The track and its capture; never `none`.
    let video: LocalVideo
    /// The sender `addTrack` returned.
    let sender: RTCRtpSender
}

/// Starting and stopping one video side, in the engine's main-actor domain.
@MainActor
extension LocalVideo {
    /// The track, if any.
    var track: RTCVideoTrack? {
        switch self {
        case .none: nil
        case .synthetic(_, let track), .camera(_, let track), .screen(_, let track): track
        }
    }

    /// Whether its capture produces frames now.
    var isRunning: Bool {
        switch self {
        case .none: false
        case .synthetic(let capture, _): capture.isRunning
        case .camera(let capture, _): capture.isRunning
        case .screen(let capture, _): capture.isRunning
        }
    }

    /// Disables the track and stops the capture.
    func stop() async {
        track?.isEnabled = false
        switch self {
        case .none: break
        case .synthetic(let capture, _): capture.stop()
        case .camera(let capture, _): await capture.stop()
        case .screen(let capture, _): await capture.stop()
        }
    }
}

/// The audio a session sends.
enum LocalAudio {
    /// No audio track; the audio transceiver receives only.
    case receiveOnly
    /// The system default microphone.
    case microphone(RTCAudioTrack)
}

/// The video a session sends, with its capture.
enum LocalVideo {
    /// No video track.
    case none
    /// Generated frames.
    case synthetic(SyntheticCapture, RTCVideoTrack)
    case camera(CameraCapture, RTCVideoTrack)
    /// A screen or window.
    case screen(ScreenShareCapturer, RTCVideoTrack)
}

/// What the call window can show as the local preview (ES 1.6.7).
package enum LocalPreview {
    /// The camera's capture session, for an `AVCaptureVideoPreviewLayer`.
    case camera(AVCaptureSession)
    /// A synthetic camera's layer, showing the last frame it sent (a test copy's stand-in camera, A76).
    case frames(CALayer)
    /// The session sends no camera video.
    case unavailable
}
