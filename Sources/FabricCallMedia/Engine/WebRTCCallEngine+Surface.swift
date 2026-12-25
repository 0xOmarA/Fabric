package import FabricCore
package import FabricVoIP
internal import Foundation
package import QuartzCore
package import ScreenCaptureKit
package import WebRTC

/// What the call window, the test host and the call tests read from the engine beyond `CallMediaEngine`:
/// remote video renderers and views, the local preview, quality sampling, statistics, the user's screen choice,
/// frame probes and the resources still held.
extension WebRTCCallEngine {
    /// Registers the content the user picked in `SCContentSharingPicker`, so a capture plan can name it.
    package func registerScreenContent(_ filter: SCContentFilter) -> ScreenShareSelection {
        let selection = ScreenShareSelection(contentID: UUID().uuidString)
        screenContent[selection] = filter
        return selection
    }

    /// Registers picked content handed over by a target that cannot import ScreenCaptureKit.
    package func registerScreenContent(_ content: PickedScreenContent) -> ScreenShareSelection {
        registerScreenContent(content.filter)
    }

    /// Registers the stand-in feed's shared window (`CaptureAccessPolicy.standInFeed`), which a plan naming it captures
    /// as drawn frames; no system picker and no screen recording.
    package func registerStandInScreen() -> ScreenShareSelection {
        let selection = ScreenShareSelection(contentID: "stand-in-" + UUID().uuidString)
        standInScreens.insert(selection)
        return selection
    }

    /// Forgets picked content once no plan will name it again.
    package func forgetScreenContent(_ selection: ScreenShareSelection) {
        screenContent[selection] = nil
        standInScreens.remove(selection)
    }

    /// Whether `selection` names content registered and not forgotten, so a plan naming it can capture.
    package func holdsScreenContent(_ selection: ScreenShareSelection) -> Bool {
        screenContent[selection] != nil || standInScreens.contains(selection)
    }

    /// A Metal view rendering the session's remote camera video (the peer's `m.usermedia` stream, or its one stream
    /// when it does not describe them), for the call window (ES 1.6.7); it stays attached until
    /// `detachRemoteVideo(_:from:)` or the end of the session.
    package func remoteVideoView(for session: MediaSessionID) throws(CallMediaFailure) -> RTCMTLNSVideoView {
        try remoteVideoView(for: session, view: .userMedia)
    }

    /// A Metal view rendering the session's remote video of `view`: the peer's camera, or its shared screen, which
    /// never draws in the camera's view (spec "Streams", CR-W14-17 (4)).
    package func remoteVideoView(for session: MediaSessionID, view: RemoteVideoPurpose) throws(CallMediaFailure)
        -> RTCMTLNSVideoView
    {
        let media = try live(session)
        let renderer = RTCMTLNSVideoView(frame: .zero)
        media.attach(renderer as any RTCVideoRenderer, to: view)
        return renderer
    }

    /// Stops feeding a renderer that `remoteVideoView(for:)` returned.
    package func detachRemoteVideo(_ renderer: any RTCVideoRenderer, from session: MediaSessionID) {
        sessions[session]?.detach(renderer)
    }

    /// The camera capture session for the call window's local preview.
    package func localPreview(for session: MediaSessionID) throws(CallMediaFailure) -> LocalPreview {
        try live(session).local.preview
    }

    /// Frames from the active share, without starting another capture or opening the picker again.
    package func screenPreview(for session: MediaSessionID) -> CALayer? {
        sessions[session]?.local.screenPreview
    }

    /// Starts or stops the 2 s quality samples that arrive as `CallMediaEvent.stats` (only while the call window
    /// is visible, ES 1.6.6).
    package func setStatisticsSampling(_ sampling: StatisticsSampling, for session: MediaSessionID) {
        guard let media = sessions[session] else {
            return
        }
        switch sampling {
        case .whileVisible: media.sampler.resume(media.peerConnection, deliver: media.deliver)
        case .paused: media.sampler.pause()
        }
    }

    /// The session's RTP counters now.
    package func statistics(of session: MediaSessionID) async throws(CallMediaFailure) -> CallStatistics {
        let media = try live(session)
        let report = await media.peerConnection.statistics()
        return CallStatistics(report)
    }

    /// Every remote camera video frame of the session from now on, with the frame counter its picture shows; the
    /// stream finishes when the session ends.
    package func remoteVideoFrames(of session: MediaSessionID) throws(CallMediaFailure) -> TrackedStream<ReceivedVideoFrame> {
        try remoteVideoFrames(of: session, view: .userMedia)
    }

    /// Every remote video frame of `view` from now on.
    package func remoteVideoFrames(of session: MediaSessionID, view: RemoteVideoPurpose) throws(CallMediaFailure)
        -> TrackedStream<ReceivedVideoFrame>
    {
        let media = try live(session)
        let frames = TrackedStream<ReceivedVideoFrame>.makeStream()
        media.attach(RemoteFrameProbe(continuation: frames.continuation), to: view)
        return frames.stream
    }

    /// The audio devices the engine plays and records through and, for the silent device, what it played to nothing and
    /// recorded: the record a call test reads instead of a speaker.
    package func audioDevices() -> EngineAudioReading {
        switch audio {
        case .none: .noFactory
        case .system: .system
        case .silent(let pump): .silent(pump.device.reading)
        }
    }

    /// What the engine still holds: sessions, running captures, power activities and retained remote tracks.
    package func resources() -> EngineResources {
        let live = sessions.values
        return EngineResources(
            sessions: live.count,
            runningCaptures: live.reduce(0) { $0 + $1.local.activeCaptures },
            powerActivities: live.filter(\.power.isHeld).count,
            retainedRemoteVideoTracks: live.reduce(0) { $0 + $1.remoteVideo.count })
    }
}

/// The audio devices of a `WebRTCCallEngine`'s factory (`WebRTCCallEngine.audioDevices()`).
package enum EngineAudioReading: Sendable, Equatable {
    /// No factory was created yet.
    case noFactory
    /// The Core Audio device over the Mac's speakers and microphone.
    case system
    /// The silent device, with what it played to nothing and recorded so far.
    case silent(SilentAudioReading)
}

/// What a `WebRTCCallEngine` holds, for diagnostics and the resource-release checks of the call tests.
package struct EngineResources: Sendable, Equatable {
    /// Media sessions not yet ended.
    package let sessions: Int
    /// Captures producing media (camera, screen, synthetic frames, an enabled microphone track).
    package let runningCaptures: Int
    /// Sessions holding a power activity.
    package let powerActivities: Int
    /// Remote video track wrappers retained for rendering.
    package let retainedRemoteVideoTracks: Int

    /// Nothing held.
    package static let idle = EngineResources(sessions: 0, runningCaptures: 0, powerActivities: 0, retainedRemoteVideoTracks: 0)
}

/// The content the user picked in `SCContentSharingPicker`, as targets that may not import ScreenCaptureKit (lint L1:
/// only FabricCallMedia does) hand it to `AccountCalls.registerScreenContent(_:)` and on to the engine.
package struct PickedScreenContent {
    /// The picker's content filter.
    package let filter: SCContentFilter

    package init(_ filter: SCContentFilter) {
        self.filter = filter
    }
}
