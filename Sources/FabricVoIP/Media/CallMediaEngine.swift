package import FabricCore
package import FabricProtocol

/// Media for one call session; implemented by FabricCallMedia over WebRTC, by a fake in unit tests (ES 1.6.5).
///
/// Every operation that throws reports a `CallMediaFailure`, so a peer-connection or TURN problem never reads as
/// a microphone problem (V8). Descriptions and candidates cross this boundary as `SignallingPayload`, so SDP
/// (which carries `a=ice-pwd`) stays unloggable from the wire to WebRTC; the engine reveals them in its own
/// file. `end` releases the peer connection, capture, power activity and retained track wrappers, finishes the
/// session's `events` stream, and is the only release path: a session the registry ends, whatever its phase,
/// is ended here (Law 20, V4, V10). The engine begins power activity itself when it reports
/// `.connection(.connected)` (ES 1.6.4 `connecting → connected`), so the protocol has no separate call for it.
///
/// ES 1.6.5 sketched descriptions and candidates as plain `SessionDescription` and `[IceCandidate]`; they cross
/// as `SignallingPayload` so the SDP's `a=ice-pwd` stays unloggable on the way.
///
/// ```swift
/// let session = try await engine.prepare(MediaSessionRequest(iceServers: servers, capture: plan))
/// let offer = try await engine.makeOffer(session, .none)
/// ```
package protocol CallMediaEngine: Sendable {
    /// Creates a peer connection with these ICE servers and capture plan.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID
    /// Creates and applies a local offer (also for ICE restarts).
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    /// Applies a remote offer and returns the applied local answer.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    /// Applies a remote answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
    /// Holds or resumes the session's sending (WebRTC's hold, CR-W14-17 (2)), before the offer that renegotiates it:
    /// `hold` replaces every sender's track by none, so no microphone, camera or screen media is sent whatever
    /// direction the offer uses, and turns each sending transceiver send-only (a receive-only one inactive);
    /// `resume` puts the same tracks and directions back, so each track keeps its mute state.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async
    /// Starts the capture of `video` and adds its track to the stream it names, before the offer that negotiates it
    /// (Turn On Camera, a share during the call). A failure adds nothing: `permissionDenied` or `noDevice` for the
    /// device, `deviceUnavailable` when it did not start.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure)
    /// Stops the capture of the video track `addVideo` added to `stream` and removes its sender, before the offer
    /// that negotiates the removal; a stream with no added track is left alone.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async
    /// Rolls back the session's local offer while it is unanswered (a failed or expired negotiation), so the
    /// connection keeps its last negotiated descriptions; does nothing otherwise.
    func rollback(_ session: MediaSessionID) async
    /// Replaces the STUN and TURN servers of the session's peer connection: the next gathering (an ICE restart) asks the
    /// relay with these credentials, not the ones the call started with, which a long call outlives.
    func setIceServers(_ session: MediaSessionID, _ servers: [IceServer]) async
    /// Adds remote candidates; the empty candidate ends remote gathering.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async
    /// Mutes or unmutes a local track. Unmuting the screen of a call placed by sharing does nothing: sharing starts
    /// again only through `shareScreen(_:_:)`, whose capture start can fail.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async
    /// Sends `tone` as DTMF in the session's audio (spec "DTMF"); a session whose audio cannot carry tones
    /// (`CallMediaEvent.keypad(.unavailable)`) sends nothing.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async
    /// Shares `selection` as the screen of a call placed by sharing, the restart from the picker (CR-W14-17 (1)):
    /// the capture switches to it and feeds the track the call already sends, which sends again, so the SDP is
    /// untouched. A failure leaves the capture stopped and the track silent: `noDevice(.screen)` for a selection
    /// that names nothing or a session that shares no screen, `permissionDenied(.screen)` only for
    /// ScreenCaptureKit's user-declined error, `deviceUnavailable(.screen)` for any other capture failure.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure)
    /// Applies what the peer says about its streams (`sdp_stream_metadata`), which decides the incoming streams
    /// that are drawn and played (spec "Streams"); the session machine hands it over before the description it
    /// came with, and again for each `m.call.sdp_stream_metadata_changed`.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async
    /// Local candidates, gathering and connection states, remote stream changes, stats; finishes at `end`. A tracked
    /// stream, so the registry's follower parks as a tracked wait between events (backbone 3.7).
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent>
    /// Closes the peer connection and releases capture.
    func end(_ session: MediaSessionID) async
    /// Whether the session's audio can carry tones now, read again from the media rather than from the last report,
    /// as the call window's More menu asks when it opens: the media can start carrying tones a moment after the
    /// description that negotiated them was applied, with nothing reporting it. A change is also reported as
    /// `CallMediaEvent.keypad`. Nil where the engine cannot tell.
    func keypad(of session: MediaSessionID) async -> KeypadAvailability?
}

extension CallMediaEngine {
    /// An engine whose sessions have no relay to ask (the tests' engines) ignores new servers.
    package func setIceServers(_ session: MediaSessionID, _ servers: [IceServer]) async {}
}

extension CallMediaEngine {
    /// An engine that cannot read it again tells nothing: the last report stands.
    package func keypad(of session: MediaSessionID) async -> KeypadAvailability? {
        nil
    }
}

/// What a new media session needs.
package struct MediaSessionRequest: Sendable, Equatable {
    /// STUN and TURN servers, already validated one URI at a time (V8).
    package let iceServers: [IceServer]
    /// What to capture.
    package let capture: CapturePlan

    /// A request.
    package init(iceServers: [IceServer], capture: CapturePlan) {
        self.iceServers = iceServers
        self.capture = capture
    }
}

/// The engine's handle of one media session.
package struct MediaSessionID: Sendable, Hashable, PublicLogValue {
    /// The engine-assigned number; reveals nothing and logs `.public`.
    package let value: UInt64

    /// A handle.
    package init(_ value: UInt64) {
        self.value = value
    }

    /// `media#<n>`.
    package var description: String { "media#\(value)" }
}

/// Whether a new offer restarts ICE.
package enum IceRestart: Sendable, Hashable {
    /// A normal offer.
    case none
    /// An offer with new ICE credentials (`m.call.negotiate` after a network change or disconnection).
    case restart
}

/// Hold or resume (`CallMediaEngine.setHold(_:_:)`).
package enum HoldChange: Sendable, Hashable {
    /// Stop sending everything.
    case hold
    /// Send again what was sent before the hold.
    case resume
}

/// A video track added to a connected call (`CallMediaEngine.addVideo(_:_:)`).
package struct AddedVideo: Sendable, Hashable {
    /// The stream its track joins (`a=msid`): the call's own stream for a voice call's camera, a new one otherwise.
    package let stream: MediaStreamID
    /// What it captures.
    package let source: AddedVideoSource

    /// An added track.
    package init(stream: MediaStreamID, source: AddedVideoSource) {
        self.stream = stream
        self.source = source
    }
}

/// What an added video track captures.
package enum AddedVideoSource: Sendable, Hashable {
    /// The camera, or generated frames standing in for it.
    case camera(CameraSource)
    /// A screen or window picked in `SCContentSharingPicker`.
    case screen(ScreenShareSelection)
}

/// A local track the user can mute.
package enum LocalTrackKind: Sendable, Hashable, CaseIterable {
    /// The microphone.
    case microphone
    /// The camera (or the synthetic picture standing in for it).
    case camera
    /// The shared screen: of a call placed by sharing, where muting it is Stop Sharing, which stops the capture and
    /// sends `video_muted` without renegotiating, or of a share started during the call, whose Stop Sharing mutes it
    /// the same way before the stream is removed (CR-W14-17 (1)).
    case screen
}

/// Whether a track sends.
package enum MuteState: Sendable, Hashable {
    /// Sending.
    case unmuted
    /// Not sending.
    case muted
}

/// What an engine reports about one session.
package enum CallMediaEvent: Sendable, Equatable {
    /// A local ICE candidate was gathered.
    case localCandidate(SignallingPayload<IceCandidate>)
    /// Local gathering finished; no more candidates follow.
    case gatheringComplete
    /// The ICE connection state changed.
    case connection(IceConnectionState)
    /// The remote streams changed.
    case remoteStreams(RemoteStreams)
    /// What of the remote streams is drawn and played changed (spec "Streams", ES 1.6.6).
    case remoteMedia(RemoteMedia)
    /// A statistics sample (every 2 s while the call window is visible).
    case stats(CallQuality)
    /// Capture failed after the session started (a device disappeared).
    case captureFailed(CallMediaFailure)
    /// Whether the session's audio can carry DTMF changed (`KeypadAvailability`): reported after each applied
    /// description, at each connection and at each hold or resume.
    case keypad(KeypadAvailability)
    /// The screen capture of a call placed by sharing stopped on its own: the system's menu bar item stopped it,
    /// the shared window closed or access was revoked. The session takes it as Stop Sharing (`video_muted`, no
    /// renegotiation, CR-W14-17 (1)), so the call goes on.
    case screenShareStopped
    /// The audio did not carry this many keypad tones the session had taken (`CallSessionRegistry.sendTone`): WebRTC
    /// refused one, kept one too long, or the audio stopped carrying tones before they went (spec "DTMF"). They and the
    /// tones after them were not sent, and the session tells the person (`MediaState.toneRefusals`).
    case tonesRefused(Int)
}

/// What sharing a screen again in a call placed by sharing came to (`CallSessionRegistry.shareScreen(_:in:)`): the
/// window shows the System Settings alert for `refused(.permissionDenied(.screen))` and "Couldn't share your
/// screen" for any other refusal (CR-W14-17 (1)).
package enum ScreenShareOutcome: Sendable, Equatable {
    /// The screen is shared and the peer was told it is no longer `video_muted`.
    case sharing
    /// The room has no call placed by sharing whose invite is out, so there is no screen stream to share into.
    case noScreenStream
    /// The capture did not start; the screen stays muted and nothing was sent.
    case refused(CallMediaFailure)
}

/// ICE connection states (WebRTC `RTCIceConnectionState`, reduced to what the session machine reads).
package enum IceConnectionState: Sendable, Hashable {
    /// Checking candidate pairs.
    case checking
    /// Connected or completed.
    case connected
    /// Lost connectivity; may recover.
    case disconnected
    /// Failed.
    case failed
    /// Closed.
    case closed
}

/// The remote streams the engine is rendering.
package struct RemoteStreams: Sendable, Hashable {
    /// Remote audio tracks.
    package let audio: Int
    /// Remote video tracks.
    package let video: Int

    /// A count of remote tracks.
    package init(audio: Int, video: Int) {
        self.audio = audio
        self.video = video
    }
}

/// The incoming media as the engine draws and plays it under the peer's `sdp_stream_metadata` (spec "Streams";
/// ES 1.6.6): the peer's camera stream and its shared screen, each its own view, so a screen never draws as the
/// camera.
///
/// Unlisted, unknown-purpose and streamless media, and every stream after the first when the peer does not
/// describe its streams, are in neither.
package struct RemoteMedia: Sendable, Hashable {
    /// The `m.usermedia` stream (the only stream of a peer that does not describe its streams).
    package let userMedia: RemoteStreamMedia
    /// The `m.screenshare` stream.
    package let screenShare: RemoteStreamMedia

    /// Nothing drawn or played.
    package static let nothing = RemoteMedia(userMedia: .absent, screenShare: .absent)

    /// A view of the remote media.
    package init(userMedia: RemoteStreamMedia, screenShare: RemoteStreamMedia) {
        self.userMedia = userMedia
        self.screenShare = screenShare
    }
}

/// What one remote stream of a purpose brings.
package enum RemoteStreamMedia: Sendable, Hashable {
    /// No such stream is received.
    case absent
    /// The stream is received: its audio and its video.
    case present(audio: RemoteAudio, video: RemoteVideo)
}

/// The audio of a remote stream.
package enum RemoteAudio: Sendable, Hashable {
    /// The stream sends no audio.
    case none
    /// Played, whatever its `audio_muted` says (spec lines 188-194).
    case playing
}

/// The video of a remote stream.
package enum RemoteVideo: Sendable, Hashable {
    /// The stream sends no video.
    case none
    /// Drawn in the stream's view.
    case drawn
    /// Not drawn because the peer set `video_muted` (spec lines 196-197): the window shows the camera-off state or
    /// ends the share in place of a black or frozen picture.
    case muted
}

/// A coarse quality indicator from WebRTC statistics.
package enum CallQuality: Sendable, Hashable {
    /// Low loss and jitter.
    case good
    /// Noticeable loss or jitter.
    case degraded
    /// Media is barely flowing.
    case poor
}

/// What to capture.
package struct CapturePlan: Sendable, Hashable {
    /// Audio source.
    package let audio: AudioCapture
    /// Video source.
    package let video: VideoCapture

    /// A plan.
    package init(audio: AudioCapture, video: VideoCapture) {
        self.audio = audio
        self.video = video
    }
}

/// Audio source of a session.
package enum AudioCapture: Sendable, Hashable {
    /// The system default input (WebRTC's audio device module follows it).
    case microphone
    /// No sending audio track: the audio transceiver is `recvOnly` (E5). Used when microphone access is
    /// denied (the user chose to answer listen-only) and in every automated test.
    case receiveOnly
}

/// Video source of a session.
package enum VideoCapture: Sendable, Hashable {
    /// A camera, system default unless pinned.
    case camera(CameraChoice)
    /// A screen or window chosen in `SCContentSharingPicker`.
    case screen(ScreenShareSelection)
    /// Generated frames carrying a frame counter (tests and the host; unsafe island, ES 6.4).
    case synthetic(SyntheticPattern)
    /// No sending video: `recvOnly` when the remote offers video, absent otherwise. Voice calls always use
    /// this; answering a video call never requires a camera (V7).
    case none
}

/// Which camera.
package enum CameraChoice: Sendable, Hashable {
    /// The system default camera.
    case systemDefault
    /// A pinned camera by its `AVCaptureDevice.uniqueID`; falls back to the default when it disappears.
    case pinned(uniqueID: String)
}

/// A screen or window the user picked; FabricCallMedia resolves the identifier against the picker's result.
package struct ScreenShareSelection: Sendable, Hashable {
    /// The picker's content identifier.
    package let contentID: String

    /// A selection.
    package init(contentID: String) {
        self.contentID = contentID
    }
}

/// Generated test video.
package enum SyntheticPattern: Sendable, Hashable {
    /// Frames whose pixels encode a running frame counter (ES E7).
    case frameCounter
    /// A bright window's worth of frames standing in for a shared screen in a test copy (`CaptureAccessPolicy.standInFeed`):
    /// the frame counter's coded bands over a white field at a window's size, so a look can read what lies over shared
    /// content without sharing the Mac's real screen.
    case sharedScreen
}

/// A capture source a failure is about.
package enum CaptureKind: Sendable, Hashable {
    /// The microphone.
    case microphone
    /// The camera.
    case camera
    /// Screen recording.
    case screen
}

/// WebRTC's own error text for a rejected description: library text, never user text, logged `.private`.
package struct EngineMessage: Sendable, Hashable {
    /// The message.
    package let text: String

    /// A message.
    package init(_ text: String) {
        self.text = text
    }
}

/// Distinct media failures; a peer-connection or TURN problem never reads as a microphone problem (V8).
package enum CallMediaFailure: Error, Sendable, Equatable {
    /// The user denied this permission.
    case permissionDenied(CaptureKind)
    /// No such device.
    case noDevice(CaptureKind)
    /// The device is in use or failed to start.
    case deviceUnavailable(CaptureKind)
    /// WebRTC rejected a description (SDP) with this message.
    case negotiationFailed(EngineMessage)
    /// The ICE server configuration was rejected even after dropping invalid URIs.
    case iceConfigurationRejected
    /// The session ID is unknown (a Fabric bug).
    case unknownSession
    /// The Mac's call devices are available only in the bundled app: this process is not the shipping app (an unbundled
    /// `swift run Fabric`, a test process or a bundle assembled for a test suite), so an engine configured for them
    /// refused the call before it asked for access or opened anything (`SystemDeviceGate`, ES 1.6.6, E5). Never a
    /// microphone, camera or permission fault.
    case outsideTheBundledApp
}
