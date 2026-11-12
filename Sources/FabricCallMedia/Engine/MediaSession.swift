internal import FabricCore
internal import FabricVoIP
internal import Foundation
internal import os
internal import WebRTC

/// Everything one media session owns, in the engine's main-actor domain (ES 1.6.6): the peer connection and its
/// delegate bridge, the local tracks and their capture, the remote video tracks it renders, the renderers
/// attached to them, the power activity, the statistics sampler and the `call.setup` interval.
///
/// Which remote media is drawn and played follows `RemoteRouting` over the applied remote description and the
/// peer's stream description (spec "Streams"): each remote video track feeds the renderers of its view (the
/// peer's camera or its shared screen) or none, and an ignored remote audio track is disabled. The routing is
/// recomputed whenever a description is applied, the receivers change or the peer redescribes its streams.
///
/// `release()` is the only way any of it ends, and the engine calls it from `end(_:)` on every path, so no
/// capture, peer connection, power activity or track wrapper outlives its call (Law 20, V4, V10). Remote video
/// tracks are retained here because `RTCRtpReceiver.track` returns a fresh wrapper on each access, and a renderer
/// attached to a released wrapper stops receiving frames (ES E6).
@MainActor
final class MediaSession {
    /// The engine's handle.
    let id: MediaSessionID
    /// The peer connection.
    let peerConnection: RTCPeerConnection
    /// The delegate bridge; the peer connection holds it weakly.
    let bridge: DelegateBridge
    /// The local tracks and their capture.
    let local: LocalMedia
    /// The session's event stream.
    let continuation: TrackedStream<CallMediaEvent>.Continuation
    /// Delivers bridge-style events (renderers, sampler, capture failures) to the engine's domain.
    let deliver: @Sendable (BridgeEvent) -> Void
    /// The reason the power activity is registered under.
    let powerReason: String
    /// The ID of the one stream the local tracks belong to.
    let stream: String

    /// Receive-only transceivers added for an offer, stopped again when the session answers instead.
    var offerTransceivers: [RTCRtpTransceiver]
    /// While this device holds the call, what each transceiver sent before: its track and direction.
    private var held: [HeldSender] = []
    /// Retained remote video tracks and the view each feeds, by receiver ID.
    private(set) var remoteVideo: [String: RetainedVideo] = [:]
    /// The renderers of each view: the first-frame watcher, probes and call-window views.
    private var renderers: [RemoteVideoPurpose: [any RTCVideoRenderer]] = [:]
    /// Probes whose streams finish with the session.
    private var probes: [RemoteFrameProbe] = []
    /// What the peer says about its streams; until it says anything, one stream (spec "Streams").
    private var remoteDescription = RemoteStreamDescription.notDescribed
    /// The routing last applied.
    private(set) var routing = RemoteRouting(sections: [], description: .notDescribed)
    /// The remote streams last reported.
    private var reportedStreams = RemoteStreams(audio: 0, video: 0)
    /// The drawn remote media last reported.
    private var reportedMedia = RemoteMedia.nothing
    /// The ICE state last reported.
    private var reportedConnection = ReportedIceState.notReported
    /// Whether the audio carries DTMF, as last reported.
    private var reportedKeypad = KeypadAvailability.unavailable

    /// Whether ICE last reported the session connected, the only time its media can flow.
    var isConnected: Bool {
        reportedConnection == .reported(.connected)
    }
    /// The power activity, from ICE connected until release.
    private(set) var power = PowerActivity.idle
    /// The quality sampler.
    let sampler: StatisticsSampler
    /// The `call.setup` interval.
    private var setup = SetupInterval.notStarted

    /// A session over a configured peer connection with its local media.
    init(
        id: MediaSessionID, peerConnection: RTCPeerConnection, bridge: DelegateBridge, local: LocalMedia,
        continuation: TrackedStream<CallMediaEvent>.Continuation, deliver: @escaping @Sendable (BridgeEvent) -> Void,
        powerReason: String, offerTransceivers: [RTCRtpTransceiver], stream: String, sampler: StatisticsSampler
    ) {
        self.sampler = sampler
        self.id = id
        self.peerConnection = peerConnection
        self.bridge = bridge
        self.local = local
        self.continuation = continuation
        self.deliver = deliver
        self.powerReason = powerReason
        self.offerTransceivers = offerTransceivers
        self.stream = stream
        renderers = [.userMedia: [FirstFrameWatcher(deliver: deliver)], .screenShare: []]
    }

    /// Whether the peer connection has an audio transceiver that is not stopped.
    var hasAudioTransceiver: Bool {
        peerConnection.transceivers.contains { $0.mediaType == .audio && !$0.isStopped }
    }

    /// Holds or resumes the session's sending (WebRTC's hold): `hold` replaces every sender's track by none, so nothing
    /// is sent whatever the next offer's directions, and turns `sendrecv` into `sendonly` and `recvonly` into
    /// `inactive`; `resume` puts each track and direction back, so each track keeps its mute state. A second hold, or a
    /// resume without a hold, changes nothing.
    func setHold(_ change: HoldChange) {
        switch change {
        case .hold:
            guard held.isEmpty else {
                return
            }
            for transceiver in peerConnection.transceivers where !transceiver.isStopped {
                let direction = transceiver.direction
                held.append(HeldSender(transceiver: transceiver, track: transceiver.sender.track, direction: direction))
                transceiver.sender.track = nil
                if let heldDirection = Self.heldForm(of: direction) {
                    TransceiverDirection.set(heldDirection, on: transceiver)
                }
            }
        case .resume:
            for sender in held where !sender.transceiver.isStopped {
                sender.transceiver.sender.track = sender.track
                TransceiverDirection.set(sender.direction, on: sender.transceiver)
            }
            held = []
        }
        reportKeypad()
    }

    /// Removes a sender `addVideo` added, so the next offer no longer sends its section (ES 1.6.6).
    ///
    /// Outside a hold this is WebRTC's `removeTrack`, which drops the track and turns `sendrecv` into `recvonly`. While
    /// held the sender has no track, and `removeTrack` then changes nothing, so the held entry is rewritten instead: it
    /// keeps no track and the direction without sending, and the transceiver takes that direction's held form. Resume
    /// therefore never sends a removed stream again and gives back only its receiving side, as a removal without a hold
    /// leaves it.
    func removeSender(_ sender: RTCRtpSender) {
        guard let index = held.firstIndex(where: { $0.transceiver.sender.senderId == sender.senderId }) else {
            _ = peerConnection.removeTrack(sender)
            return
        }
        let entry = held[index]
        let direction = Self.withoutSending(entry.direction)
        held[index] = HeldSender(transceiver: entry.transceiver, track: nil, direction: direction)
        TransceiverDirection.set(Self.heldForm(of: direction) ?? direction, on: entry.transceiver)
    }

    /// The direction a hold gives a transceiver of `direction`: sending stays only as `sendonly` (with no track) and
    /// receiving stops; nothing for a direction the hold leaves as it is.
    private static func heldForm(of direction: RTCRtpTransceiverDirection) -> RTCRtpTransceiverDirection? {
        switch direction {
        case .sendRecv: .sendOnly
        case .recvOnly: .inactive
        case .sendOnly, .inactive, .stopped: nil
        @unknown default: nil
        }
    }

    /// `direction` with its sending side removed, as `removeTrack` changes it.
    private static func withoutSending(_ direction: RTCRtpTransceiverDirection) -> RTCRtpTransceiverDirection {
        switch direction {
        case .sendRecv: .recvOnly
        case .sendOnly: .inactive
        case .recvOnly, .inactive, .stopped: direction
        @unknown default: direction
        }
    }

    /// Begins the `call.setup` interval at the session's first local description.
    func beginSetup() {
        guard case .notStarted = setup else {
            return
        }
        setup = .running(Signposts.begin(.callSetup))
    }

    /// Ends the `call.setup` interval (first remote frame, or connected without remote video).
    func finishSetup() {
        guard case .running(let interval) = setup else {
            return
        }
        interval.end()
        setup = .finished
    }

    /// Applies an ICE state: reports changes, begins the power activity at the first connection, and ends the
    /// setup interval there when no remote video is coming.
    ///
    /// Each connection is followed by the remote streams again: the session machine records streams only in
    /// `connected`, and the remote description was usually applied while it was still connecting.
    func connectionChanged(_ state: PeerIceState) {
        let reported = state.reported
        guard reported != reportedConnection, case .reported(let connection) = reported else {
            return
        }
        reportedConnection = reported
        continuation.yield(.connection(connection))
        guard connection == .connected else {
            return
        }
        let video = reportedMedia.drawsVideo || SendingMedia(sdp: peerConnection.localDescription?.sdp ?? "").video > 0
        power.begin(reason: powerReason, display: video ? .keepAwake : .mayDim)
        if reportedMedia.userMedia.video != .drawn {
            finishSetup()
        }
        continuation.yield(.remoteStreams(reportedStreams))
        continuation.yield(.remoteMedia(reportedMedia))
        reportedKeypad = keypad
        continuation.yield(.keypad(reportedKeypad))
    }

    /// Takes the peer's new stream description and routes the remote media again.
    func describe(_ description: RemoteStreamDescription) {
        remoteDescription = description
        refreshRemoteMedia()
    }

    /// Retains new remote video tracks, routes every remote track (`RemoteRouting`), and reports the remote streams
    /// and the drawn media when they changed.
    func refreshRemoteMedia() {
        let sdp = peerConnection.remoteDescription?.sdp ?? ""
        routing = RemoteRouting(sections: RemoteSections(sdp: sdp).sections, description: remoteDescription)
        for transceiver in peerConnection.transceivers where !transceiver.isStopped {
            let planned = routing.routes[transceiver.mid]
            let receiver = transceiver.receiver
            switch transceiver.mediaType {
            case .audio:
                receiver.track?.isEnabled = planned == .played
            case .video:
                guard let track = remoteVideo[receiver.receiverId]?.track ?? (receiver.track as? RTCVideoTrack) else {
                    continue
                }
                feed(track, of: receiver.receiverId, to: planned.flatMap(\.view))
            case .data, .unsupported, .any:
                continue
            @unknown default:
                continue
            }
        }
        let sending = SendingMedia(sdp: sdp)
        let streams = RemoteStreams(audio: sending.audio, video: sending.video)
        if streams != reportedStreams {
            reportedStreams = streams
            continuation.yield(.remoteStreams(streams))
        }
        if routing.media != reportedMedia {
            reportedMedia = routing.media
            continuation.yield(.remoteMedia(routing.media))
        }
        reportKeypad()
    }

    /// The DTMF sender of the audio track this session sends, while it has one: none for receive-only audio and while
    /// the call is held (the hold took the track off the sender).
    private var toneSender: (any RTCDtmfSender)? {
        peerConnection.transceivers
            .first { $0.mediaType == .audio && !$0.isStopped && $0.sender.track != nil }?
            .sender.dtmfSender
    }

    /// Whether the audio carries DTMF now.
    private var keypad: KeypadAvailability {
        toneSender?.canInsertDtmf == true ? .available : .unavailable
    }

    /// Reports whether the audio carries DTMF when that changed: WebRTC's `canInsertDtmf`, true once the applied
    /// descriptions negotiated a `telephone-event` codec for a sending audio track.
    func reportKeypad() {
        let keypad = keypad
        guard keypad != reportedKeypad else {
            return
        }
        reportedKeypad = keypad
        continuation.yield(.keypad(keypad))
    }

    /// Sends `tone` as an RFC 4733 telephone event of `toneLength`, queued after any tone still playing; nothing when the
    /// audio cannot carry tones. WebRTC times the tone on its own worker thread.
    func send(_ tone: DialTone) {
        guard let sender = toneSender, sender.canInsertDtmf else {
            Log.voip.notice("a keypad tone was not sent: the call's audio carries no tones: \(self.id.description, privacy: .public)")
            return
        }
        let queued = sender.remainingTones() + String(tone.character)
        if !sender.insertDtmf(queued, duration: Self.toneLength, interToneGap: Self.toneGap) {
            Log.voip.notice("WebRTC refused a keypad tone: \(self.id.description, privacy: .public)")
        }
    }

    /// How long each tone sounds: WebRTC's and the W3C `insertDTMF` default.
    static let toneLength: TimeInterval = 0.1
    /// The silence between queued tones: WebRTC's and the W3C `insertDTMF` default.
    static let toneGap: TimeInterval = 0.07

    /// Retains `track` and moves it to the renderers of `view`, or to none.
    private func feed(_ track: RTCVideoTrack, of receiver: String, to view: RemoteVideoPurpose?) {
        let previous = remoteVideo[receiver]
        remoteVideo[receiver] = RetainedVideo(track: track, view: view)
        if let previous, previous.view == view {
            return
        }
        if let before = previous?.view {
            for renderer in renderers[before] ?? [] {
                track.remove(renderer)
            }
        }
        if let view {
            for renderer in renderers[view] ?? [] {
                track.add(renderer)
            }
        }
    }

    /// Attaches a renderer to every current and future remote video track of `view`.
    func attach(_ renderer: any RTCVideoRenderer, to view: RemoteVideoPurpose) {
        renderers[view, default: []].append(renderer)
        for retained in remoteVideo.values where retained.view == view {
            retained.track.add(renderer)
        }
    }

    /// Detaches a renderer the session no longer feeds, from whichever view it was in.
    func detach(_ renderer: any RTCVideoRenderer) {
        for view in renderers.keys {
            renderers[view]?.removeAll { $0 === renderer }
        }
        for retained in remoteVideo.values {
            retained.track.remove(renderer)
        }
    }

    /// Adds a frame probe to `view`, finished with the session.
    func attach(_ probe: RemoteFrameProbe, to view: RemoteVideoPurpose) {
        probes.append(probe)
        attach(probe as any RTCVideoRenderer, to: view)
    }

    /// Releases everything: sampling, power, renderers and retained tracks, the peer connection, capture, and
    /// the event streams.
    func release() async {
        sampler.pause()
        power.end()
        for retained in remoteVideo.values {
            for renderer in renderers.values.joined() {
                retained.track.remove(renderer)
            }
        }
        remoteVideo = [:]
        renderers = [:]
        offerTransceivers = []
        held = []
        peerConnection.close()
        await local.stop()
        for probe in probes {
            probe.finish()
        }
        probes = []
        if case .running(let interval) = setup {
            interval.end()
        }
        setup = .finished
        continuation.finish()
    }
}

/// What one transceiver sent before the hold.
private struct HeldSender {
    /// The transceiver.
    let transceiver: RTCRtpTransceiver
    /// Its sender's track, if it had one.
    let track: RTCMediaStreamTrack?
    /// Its direction.
    let direction: RTCRtpTransceiverDirection
}

/// The `call.setup` signpost interval of one session.
private enum SetupInterval {
    /// No local description yet.
    case notStarted
    /// Begun at the first local description.
    case running(ActiveSignpost)
    /// Ended (first remote frame, connection without remote video, or release).
    case finished
}

/// A retained remote video track and the view it feeds, if any.
struct RetainedVideo {
    /// The track wrapper, kept because the receiver hands out a fresh one on each access (ES E6).
    let track: RTCVideoTrack
    /// The view whose renderers it feeds; none when it is not drawn.
    let view: RemoteVideoPurpose?
}

/// The view a route feeds.
extension RemoteRoute {
    /// The view of a drawn video route.
    var view: RemoteVideoPurpose? {
        switch self {
        case .drawn(let view): view
        case .played, .silenced, .notDrawn: nil
        }
    }
}

/// What the drawn remote media means for the power activity.
extension RemoteMedia {
    /// Whether any remote video is drawn, which keeps the display awake during the call.
    var drawsVideo: Bool {
        [userMedia, screenShare].contains { media in
            guard case .present(_, .drawn) = media else {
                return false
            }
            return true
        }
    }
}

/// The video of a remote stream of one purpose, as the setup interval reads it.
extension RemoteStreamMedia {
    /// The stream's video, `none` when the stream is absent.
    var video: RemoteVideo {
        switch self {
        case .absent: .none
        case .present(_, let video): video
        }
    }
}
