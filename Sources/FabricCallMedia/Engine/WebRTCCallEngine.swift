package import FabricProtocol
package import FabricVoIP
package import FabricCore
internal import FabricWebRTCAudio
internal import Foundation
internal import os
internal import ScreenCaptureKit
internal import Synchronization
internal import WebRTC

/// The `CallMediaEngine` over Google WebRTC M154 (ES 1.6.6), constructed only by the UI role's composition root
/// and by call tests.
///
/// Isolation: the engine is `@MainActor`, the one domain that owns every WebRTC object (factory, sources,
/// capturers, peer connections, retained track wrappers) together with the call window's `NSView` renderer
/// (ES E2, E6). WebRTC's wrappers forward their work to WebRTC's signalling and worker threads, so an engine call
/// is a few dispatches; capture, encoding, decoding and network I/O never run on the main thread. Delegate
/// callbacks, renderer events and statistics reach the domain through `DelegateBridge` as `Sendable` values
/// re-enqueued on the main queue. The engine's only tasks are the tick loops of its statistics samplers and synthetic
/// captures, tracked roots of `time`'s activity that their part owns and cancels (BB 6.4, 3.7); each session's events
/// are a `TrackedStream`, so the registry's follower parks as a tracked wait between them.
///
/// The factory is created when the first call is prepared or when a ring arrives (`prewarm()`), never at launch, over the
/// audio devices the configuration names: WebRTC's default module over the Mac's speakers and microphone in the app, the
/// `SilentAudioDevice` everywhere else, whose `SilentAudioPump` ticks on `time` while a session's media is connected. An
/// engine whose configuration names the Mac's devices in a process that is not the shipping app (`SystemDeviceGate`)
/// refuses every call with `outsideTheBundledApp` before it asks for access or creates a factory, so no test can make a
/// sound or open a device. A test engine's screen picker is silent (`SilentContentSharingPicker`), so no test shows the
/// system's picker.
/// Each session's media is described by `MediaSession`; `end(_:)` releases all of it on every path. The SDP and
/// candidates the session machine hands over stay wrapped in `SignallingPayload` until `EngineSignalling`, the one
/// file that reveals them.
///
/// ```swift
/// let engine = WebRTCCallEngine(configuration: .app, time: .system)
/// let registry = CallSessionRegistry(ownUser: me, engine: engine, sender: sends, iceServers: turn, time: .system)
/// ```
@MainActor
package final class WebRTCCallEngine {
    /// Capture policy and power reason.
    package let configuration: CallMediaConfiguration
    /// The clocks the samplers and synthetic captures tick on, and the activity their loops are counted in.
    private let time: TimeSource
    /// Narrows or authorises capture plans.
    private let authorizer: CaptureAuthorizer
    /// Whether this process lets the engine open the devices its configuration names (`SystemDeviceGate`); always
    /// allowed for a configuration that names none.
    private let devices: SystemDeviceGate
    /// The factory, once created.
    private var factory: FactoryState = .notCreated
    /// Live media sessions.
    var sessions: [MediaSessionID: MediaSession] = [:]
    private var nextSession = MediaSessionID(1)
    /// Streams created by `prepare` and not yet taken by `events(_:)`; read without the main actor.
    private nonisolated let pendingStreams = Mutex<[MediaSessionID: TrackedStream<CallMediaEvent>]>([:])
    /// Screen content the user picked, by selection.
    var screenContent: [ScreenShareSelection: SCContentFilter] = [:]
    /// The stand-in feed's shared windows (`registerStandInScreen()`), which have no system content.
    var standInScreens: Set<ScreenShareSelection> = []
    /// Whether the system's screen picker is active: while a pick waits or a share runs (DESIGN.md 3.25.6).
    package let sharing: ScreenSharingActivity

    /// An engine with `configuration`, timing samples and synthetic frames on `time`, reading capture access from
    /// `access`, keeping the screen picker active through `sharing`.
    ///
    /// Without `access` and `sharing` they follow the configuration: an engine for the Mac's devices (`.app`) reads
    /// AVFoundation's capture access and drives the system's `SCContentSharingPicker`, both behind `SystemDeviceGate`; a
    /// test engine (`.automated`, `.suiteBundle`) asks nothing (`NoCaptureAccess`) and its picker is
    /// `SilentContentSharingPicker`, which never shows a window: a pick on it answers `unavailable` at once.
    package init(
        configuration: CallMediaConfiguration, time: TimeSource, access: (any CaptureAccessProvider)? = nil, sharing: ScreenSharingActivity? = nil
    ) {
        self.configuration = configuration
        self.time = time
        let system = configuration.opensSystemDevices
        self.sharing = sharing ?? ScreenSharingActivity(picker: system ? SystemContentSharingPicker() : SilentContentSharingPicker())
        authorizer = CaptureAuthorizer(policy: configuration.captureAccess, access: access ?? (system ? SystemCaptureAccess() : NoCaptureAccess()))
        devices = system ? SystemDeviceGate.standing(of: .main) : .allowed
    }

    /// Creates the factory ahead of a call, when a ring arrives, so answering does not pay for it; an engine refused the
    /// Mac's devices creates none.
    package func prewarm() {
        guard devices == .allowed else {
            Self.logRefusal()
            return
        }
        _ = ensureFactory()
    }

    /// Creates a peer connection with the plan's local media; the plan is authorised or narrowed first. Every local
    /// track joins the one stream the requested plan describes (`CapturePlan.stream`), whose ID the session machine
    /// writes into `sdp_stream_metadata`.
    ///
    /// An engine refused the Mac's devices (`SystemDeviceGate.refused`) fails every plan with `outsideTheBundledApp`
    /// before anything is asked or created, never with a device's own failure.
    package func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        guard devices == .allowed else {
            Self.logRefusal()
            throw .outsideTheBundledApp
        }
        let plan = try await authorizer.resolve(request.capture)
        let stream = request.capture.stream.id.rawValue
        let factory = ensureFactory()
        let id = nextSession
        nextSession = MediaSessionID(id.value &+ 1)
        let deliver = deliverer(for: id)
        let bridge = DelegateBridge(deliver: deliver)
        guard
            let peerConnection = factory.peerConnection(
                with: EngineSignalling.configuration(iceServers: request.iceServers, timing: configuration.iceTiming),
                constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: bridge)
        else {
            throw .iceConfigurationRejected
        }
        let local: LocalMedia
        do {
            local = try await LocalMedia.start(
                plan, factory: factory, screen: { [screenContent] in screenContent[$0] }, sharing: sharing, report: deliver, time: time)
        } catch {
            peerConnection.close()
            throw error
        }
        var offerTransceivers: [RTCRtpTransceiver] = []
        var refused: [CaptureKind] = []
        if let track = local.audioTrack {
            if peerConnection.add(track, streamIds: [stream]) == nil {
                refused.append(.microphone)
            }
        } else if let receiveOnly = peerConnection.addTransceiver(of: .audio, init: Self.receiveOnlyAudio(stream: stream)) {
            offerTransceivers.append(receiveOnly)
        } else {
            refused.append(.microphone)
        }
        if let track = local.videoTrack, peerConnection.add(track, streamIds: [stream]) == nil {
            refused.append(local.videoKind)
        }
        if let kind = refused.first {
            peerConnection.close()
            await local.stop()
            throw .deviceUnavailable(kind)
        }
        let events = TrackedStream<CallMediaEvent>.makeStream()
        pendingStreams.withLock { $0[id] = events.stream }
        sessions[id] = MediaSession(
            id: id, peerConnection: peerConnection, bridge: bridge, local: local, continuation: events.continuation,
            deliver: deliver, powerReason: configuration.powerActivityReason, offerTransceivers: offerTransceivers,
            stream: stream, sampler: StatisticsSampler(time: time), time: time)
        Log.voip.info("media session prepared: \(id, privacy: .public)")
        return id
    }

    /// Creates and applies a local offer (a restart asks WebRTC for new ICE credentials).
    ///
    /// A session without a sending audio track has a receive-only audio transceiver from `prepare`, created before
    /// the video track so the offer lists audio first; should an answer have stopped it, a first offer adds it
    /// again, because a call always negotiates audio.
    package func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        let media = try live(session)
        let constraints: RTCMediaConstraints
        switch restart {
        case .none:
            if !media.hasAudioTransceiver {
                guard let receiveOnly = media.peerConnection.addTransceiver(of: .audio, init: Self.receiveOnlyAudio(stream: media.stream)) else {
                    throw .deviceUnavailable(.microphone)
                }
                media.offerTransceivers.append(receiveOnly)
            }
            constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        case .restart:
            constraints = RTCMediaConstraints(
                mandatoryConstraints: [kRTCMediaConstraintsIceRestart: kRTCMediaConstraintsValueTrue],
                optionalConstraints: nil)
        }
        let offer = try await Self.negotiating { () async throws -> RTCSessionDescription in
            let offer = try await media.peerConnection.offer(for: constraints)
            try await media.peerConnection.setLocalDescription(offer)
            return offer
        }
        try stillLive(media)
        media.beginSetup()
        return EngineSignalling.payload(offer)
    }

    /// Applies a remote offer and returns the applied local answer.
    ///
    /// A receive-only transceiver `prepare` added for an offer is stopped first while it was never negotiated:
    /// `addTransceiver` transceivers are not matched to a remote offer's sections, which WebRTC answers
    /// `recvonly` from new transceivers instead. When the session has an unanswered local offer (glare: the
    /// incoming call won, ES 1.6.4), that offer is rolled back before; the local tracks were added with
    /// `addTrack`, so the remote offer's sections take them over and the prepared media is reused. A remote
    /// renegotiation offer (`m.call.negotiate`) finds everything negotiated and changes nothing here.
    package func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        let media = try live(session)
        let remote = try EngineSignalling.webRTCDescription(offer)
        if media.peerConnection.signalingState == .haveLocalOffer {
            try await Self.negotiating { () async throws in
                try await media.peerConnection.setLocalDescription(RTCSessionDescription(type: .rollback, sdp: ""))
            }
        }
        for transceiver in media.offerTransceivers where transceiver.mid.isEmpty {
            transceiver.stopInternal()
        }
        media.offerTransceivers.removeAll(where: \.isStopped)
        let answer = try await Self.negotiating { () async throws -> RTCSessionDescription in
            try await media.peerConnection.setRemoteDescription(remote)
            let answer = try await media.peerConnection.answer(
                for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
            try await media.peerConnection.setLocalDescription(answer)
            return answer
        }
        try stillLive(media)
        media.refreshRemoteMedia()
        media.beginSetup()
        return EngineSignalling.payload(answer)
    }

    /// Applies a remote answer.
    package func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        let media = try live(session)
        let remote = try EngineSignalling.webRTCDescription(answer)
        try await Self.negotiating { () async throws in
            try await media.peerConnection.setRemoteDescription(remote)
        }
        try stillLive(media)
        media.refreshRemoteMedia()
    }

    /// Holds or resumes the session's sending before the offer that renegotiates it (`MediaSession.setHold(_:)`).
    package func setHold(_ session: MediaSessionID, _ change: HoldChange) async {
        sessions[session]?.setHold(change)
    }

    /// Starts the capture of `video` (authorised as `prepare` authorises a plan: under `neverRequest` only synthetic
    /// frames) and adds its track to the stream it names, so the next offer negotiates it. A failure adds nothing, and
    /// a session ended while the capture started stops it again.
    package func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        let media = try live(session)
        let requested: VideoCapture =
            switch video.source {
            case .camera(.camera(let choice)): .camera(choice)
            case .camera(.synthetic(let pattern)): .synthetic(pattern)
            case .screen(let selection): .screen(selection)
            }
        let kind: CaptureKind =
            switch video.source {
            case .camera: .camera
            case .screen: .screen
            }
        let plan = try await authorizer.resolve(CapturePlan(audio: .receiveOnly, video: requested))
        guard plan.video != .none else {
            throw .noDevice(kind)
        }
        let started = try await LocalMedia.startVideo(
            plan.video, factory: ensureFactory(), screen: { [screenContent] in screenContent[$0] }, sharing: sharing, report: media.deliver,
            time: time, trackSuffix: "-" + video.stream.rawValue)
        guard sessions[session] === media, let track = started.track else {
            await started.stop()
            throw .unknownSession
        }
        guard let sender = media.peerConnection.add(track, streamIds: [video.stream.rawValue]) else {
            await started.stop()
            throw .deviceUnavailable(kind)
        }
        media.local.keep(AddedTrack(stream: video.stream, video: started, sender: sender))
    }

    /// Stops the capture of the tracks `addVideo` added to `stream` and removes their senders, so the next offer
    /// negotiates their sections as not sending, also when they are removed while the call is held.
    package func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {
        guard let media = sessions[session] else {
            return
        }
        for track in media.local.removeAdded(stream) {
            media.removeSender(track.sender)
            await track.video.stop()
        }
    }

    /// Rolls back the session's unanswered local offer; a session in any other signalling state is left alone.
    package func rollback(_ session: MediaSessionID) async {
        guard let media = sessions[session], media.peerConnection.signalingState == .haveLocalOffer else {
            return
        }
        do {
            try await Self.negotiating { () async throws in
                try await media.peerConnection.setLocalDescription(RTCSessionDescription(type: .rollback, sdp: ""))
            }
        } catch {
            Log.voip.notice("an unanswered offer was not rolled back: \(session, privacy: .public)")
        }
    }

    /// Replaces the peer connection's STUN and TURN servers, keeping the rest of its configuration: WebRTC asks the relay
    /// with them at the next gathering, the ICE restart that follows. A configuration WebRTC refuses leaves the old
    /// servers in place and is logged.
    package func setIceServers(_ session: MediaSessionID, _ servers: [IceServer]) async {
        guard let media = sessions[session] else {
            return
        }
        let configuration = media.peerConnection.configuration
        configuration.iceServers = EngineSignalling.webRTCServers(servers)
        if !media.peerConnection.setConfiguration(configuration) {
            Log.voip.notice("a call's new relay servers were refused: \(session, privacy: .public)")
        }
    }

    /// Adds remote candidates; the end-of-candidates marker and candidates without a media section are skipped,
    /// and a candidate WebRTC refuses is logged and dropped (the others still connect).
    package func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {
        guard let media = sessions[session] else {
            return
        }
        for candidate in candidates.elements {
            switch EngineSignalling.remoteCandidate(candidate) {
            case .candidate(let webRTC):
                do {
                    try await media.peerConnection.add(webRTC)
                } catch {
                    Log.voip.debug("remote candidate refused: \(session, privacy: .public)")
                }
            case .endOfCandidates, .unplaceable:
                continue
            }
        }
    }

    /// Mutes or unmutes a local track.
    package func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {
        await sessions[session]?.local.setMute(track, state)
    }

    /// Sends one keypad tone as DTMF in the session's audio (`MediaSession.send(_:)`).
    package func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {
        sessions[session]?.send(tone)
    }

    /// Whether the session's audio can carry tones now: WebRTC's `canInsertDtmf` read again, a change reported too.
    package func keypad(of session: MediaSessionID) async -> KeypadAvailability? {
        guard let media = sessions[session] else {
            return nil
        }
        media.reportKeypad()
        return media.keypad
    }

    /// Shares the content `selection` names in the session's screen track (the restart from the picker in a call
    /// placed by sharing): the capture switches to it and the track sends again, with no renegotiation. A session
    /// ended while the capture started stops it again, so no capture outlives its session.
    package func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {
        let media = try live(session)
        if standInScreens.contains(selection) {
            guard case .synthetic(let capture, let track) = media.local.video, capture.pattern == .sharedScreen else {
                throw .noDevice(.screen)
            }
            capture.start()
            track.isEnabled = true
            return
        }
        guard let filter = screenContent[selection] else {
            throw .noDevice(.screen)
        }
        try await media.local.share(filter)
        guard sessions[session] === media else {
            await media.local.stop()
            throw .unknownSession
        }
    }

    /// Routes the session's remote media under the peer's new stream description.
    package func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {
        sessions[session]?.describe(description)
    }

    /// The session's events, once; a second call, or a call for an unknown session, gets a finished stream.
    package nonisolated func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        if let pending = pendingStreams.withLock({ $0.removeValue(forKey: session) }) {
            return pending
        }
        let finished = TrackedStream<CallMediaEvent>.makeStream()
        finished.continuation.finish()
        return finished.stream
    }

    /// Closes the peer connection and releases capture, power activity, renderers and tracks; idempotent.
    package func end(_ session: MediaSessionID) async {
        _ = pendingStreams.withLock { $0.removeValue(forKey: session) }
        guard let media = sessions.removeValue(forKey: session) else {
            return
        }
        await media.release()
        followConnections()
        Log.voip.info("media session ended: \(session, privacy: .public)")
    }

    /// The receive-only audio transceiver of a session that sends no audio (E5: no microphone is opened), in the
    /// session's one stream.
    private static func receiveOnlyAudio(stream: String) -> RTCRtpTransceiverInit {
        let receiveOnly = RTCRtpTransceiverInit()
        receiveOnly.direction = .recvOnly
        receiveOnly.streamIds = [stream]
        return receiveOnly
    }

    /// Checks, after an `await`, that `media` was not ended meanwhile (the main actor is reentrant at every
    /// suspension), so a released session is never touched again.
    private func stillLive(_ media: MediaSession) throws(CallMediaFailure) {
        guard sessions[media.id] === media else {
            throw .unknownSession
        }
    }

    /// The live session, or `unknownSession`.
    func live(_ session: MediaSessionID) throws(CallMediaFailure) -> MediaSession {
        guard let media = sessions[session] else {
            throw .unknownSession
        }
        return media
    }

    /// The factory, created on first use with WebRTC's default codecs over the configuration's audio devices (call tests
    /// build their stand-in peers on it). The Mac's devices are used only when the configuration names them and the
    /// process may open them; otherwise the factory plays and records through a `SilentAudioDevice`.
    func ensureFactory() -> RTCPeerConnectionFactory {
        switch factory {
        case .created(let existing, _):
            return existing
        case .notCreated:
            let encoders = RTCDefaultVideoEncoderFactory()
            let decoders = RTCDefaultVideoDecoderFactory()
            let created: RTCPeerConnectionFactory
            let audio: EngineAudio
            switch (configuration.audio, devices) {
            case (.system, .allowed):
                created = RTCPeerConnectionFactory(
                    encoderFactory: encoders, decoderFactory: decoders, audioDevice: FabricSystemCallAudioDevice())
                audio = .system
            case (.system, .refused), (.silent, _):
                let device = SilentAudioDevice()
                created = RTCPeerConnectionFactory(encoderFactory: encoders, decoderFactory: decoders, audioDevice: device)
                audio = .silent(SilentAudioPump(device: device, time: time))
            }
            factory = .created(created, audio)
            Log.voip.notice("WebRTC factory created")
            return created
        }
    }

    /// The audio devices of the factory, once created.
    var audio: EngineAudio {
        switch factory {
        case .notCreated: .none
        case .created(_, let audio): audio
        }
    }

    /// Runs the silent device's pump while a session's media is connected, the only time audio can flow, and stops it
    /// otherwise, so an engine with no connected call keeps no tick loop on its clock.
    private func followConnections() {
        guard let pump = audio.pump else {
            return
        }
        if sessions.values.contains(where: \.isConnected) {
            pump.start()
        } else {
            pump.stop()
        }
    }

    /// Logs an engine refused the Mac's devices.
    private static func logRefusal() {
        Log.voip.fault("a call engine configured for the Mac's devices was refused them: \(SystemDeviceGate.refusal, privacy: .public)")
    }

    /// The delivery closure of a session: re-enqueues each event on the main queue for the engine to apply.
    private func deliverer(for session: MediaSessionID) -> @Sendable (BridgeEvent) -> Void {
        { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.apply(event, to: session)
                }
            }
        }
    }

    /// Applies one bridge event to a live session; events of an ended session are dropped.
    private func apply(_ event: BridgeEvent, to session: MediaSessionID) {
        guard let media = sessions[session] else {
            return
        }
        switch event {
        case .localCandidate(let candidate): media.continuation.yield(.localCandidate(candidate))
        case .gatheringComplete: media.continuation.yield(.gatheringComplete)
        case .connection(let state):
            media.connectionChanged(state)
            followConnections()
        case .receiversChanged: media.refreshRemoteMedia()
        case .firstRemoteFrame: media.finishSetup()
        case .stats(let quality): media.continuation.yield(.stats(quality))
        case .captureFailed(let failure): media.continuation.yield(.captureFailed(failure))
        case .screenShareStopped: media.continuation.yield(.screenShareStopped)
        }
    }

    /// Runs WebRTC negotiation calls, turning their `NSError` into `negotiationFailed` with WebRTC's text.
    private static func negotiating<Value>(_ body: () async throws -> Value) async throws(CallMediaFailure) -> Value {
        do {
            return try await body()
        } catch {
            throw .negotiationFailed(EngineMessage(error.localizedDescription))
        }
    }
}

/// The engine is a `CallMediaEngine` from any isolation: its main-actor methods are `async`, so callers hop to
/// the main actor, and `events(_:)` is `nonisolated`.
extension WebRTCCallEngine: nonisolated CallMediaEngine {}

/// The factory, once created.
private enum FactoryState {
    /// No call was prepared and no ring arrived yet.
    case notCreated
    /// The one factory of the engine and the audio devices it plays and records through.
    case created(RTCPeerConnectionFactory, EngineAudio)
}

/// The audio devices of an engine's factory.
@MainActor
enum EngineAudio {
    /// No factory yet.
    case none
    /// WebRTC's default module over the Mac's speakers and microphone.
    case system
    /// The silent device and the pump that ticks it.
    case silent(SilentAudioPump)

    /// The pump of the silent device, if that is the factory's.
    var pump: SilentAudioPump? {
        switch self {
        case .none, .system: nil
        case .silent(let pump): pump
        }
    }
}
