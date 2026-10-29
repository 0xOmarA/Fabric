package import AVFoundation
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
/// sharing). `stop()` stops every capture and is the only release.
@MainActor
final class LocalMedia {
    /// The audio side.
    let audio: LocalAudio
    /// The video side.
    let video: LocalVideo

    /// Tracks already started.
    private init(audio: LocalAudio, video: LocalVideo) {
        self.audio = audio
        self.video = video
    }

    /// Creates the tracks of `plan` and starts their capture, synthetic frames timed on `time`; a capture that fails to
    /// start throws, with every capture already started stopped again.
    static func start(
        _ plan: CapturePlan, factory: RTCPeerConnectionFactory, screen: (ScreenShareSelection) -> SCContentFilter?,
        report: @escaping @Sendable (BridgeEvent) -> Void, time: TimeSource
    ) async throws(CallMediaFailure) -> LocalMedia {
        let audio: LocalAudio =
            switch plan.audio {
            case .receiveOnly: .receiveOnly
            case .microphone:
                .microphone(
                    factory.audioTrack(
                        with: factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)),
                        trackId: "fabric-audio"))
            }
        let video: LocalVideo
        switch plan.video {
        case .none:
            video = .none
        case .synthetic:
            let source = factory.videoSource()
            let capture = SyntheticCapture(source: source, time: time)
            capture.start()
            video = .synthetic(capture, factory.videoTrack(with: source, trackId: "fabric-video"))
        case .camera(let choice):
            let source = factory.videoSource()
            let capture = CameraCapture(source: source, choice: choice, report: report)
            try await capture.start()
            video = .camera(capture, factory.videoTrack(with: source, trackId: "fabric-video"))
        case .screen(let selection):
            guard let filter = screen(selection) else {
                throw .noDevice(.screen)
            }
            let source = factory.videoSource(forScreenCast: true)
            let capture = ScreenShareCapturer(filter: filter, source: source, report: report)
            try await capture.start()
            video = .screen(capture, factory.videoTrack(with: source, trackId: "fabric-screen"))
        }
        return LocalMedia(audio: audio, video: video)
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

    /// How many captures are producing media now.
    var activeCaptures: Int {
        let videoRunning: Bool =
            switch video {
            case .none: false
            case .synthetic(let capture, _): capture.isRunning
            case .camera(let capture, _): capture.isRunning
            case .screen(let capture, _): capture.isRunning
            }
        let audioRunning: Bool =
            switch audio {
            case .receiveOnly: false
            case .microphone(let track): track.isEnabled
            }
        return (videoRunning ? 1 : 0) + (audioRunning ? 1 : 0)
    }

    /// The camera's capture session for the local preview, when the video comes from a camera.
    var preview: LocalPreview {
        switch video {
        case .camera(let capture, _): .camera(capture.previewSession)
        case .none, .synthetic, .screen: .unavailable
        }
    }

    /// Mutes or unmutes a local track; a track the session does not send is left alone.
    ///
    /// The camera's mute disables the camera (or synthetic) track. The screen's mute is Stop Sharing in a call
    /// placed by sharing: the track is disabled and the screen capture stops at once (CR-W14-17 (1): only
    /// `video_muted` changes, never the SDP). Unmuting the screen does nothing: sharing starts again only through
    /// `share(_:)`, whose failure the caller hears of.
    func setMute(_ track: LocalTrackKind, _ state: MuteState) async {
        let enabled = state == .unmuted
        switch (track, video) {
        case (.microphone, _):
            audioTrack?.isEnabled = enabled
        case (.camera, .camera(_, let videoTrack)), (.camera, .synthetic(_, let videoTrack)):
            videoTrack.isEnabled = enabled
        case (.screen, .screen(let capture, let videoTrack)):
            switch state {
            case .muted:
                videoTrack.isEnabled = false
                await capture.stop()
            case .unmuted:
                return
            }
        case (.camera, .none), (.camera, .screen), (.screen, .none), (.screen, .synthetic), (.screen, .camera):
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

    /// Stops every capture and disables the tracks.
    func stop() async {
        audioTrack?.isEnabled = false
        videoTrack?.isEnabled = false
        switch video {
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
    /// A camera.
    case camera(CameraCapture, RTCVideoTrack)
    /// A screen or window.
    case screen(ScreenShareCapturer, RTCVideoTrack)
}

/// What the call window can show as the local preview (ES 1.6.7).
package enum LocalPreview {
    /// The camera's capture session, for an `AVCaptureVideoPreviewLayer`.
    case camera(AVCaptureSession)
    /// The session sends no camera video.
    case unavailable
}
