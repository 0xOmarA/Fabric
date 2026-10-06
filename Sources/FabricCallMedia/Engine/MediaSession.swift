internal import FabricCore
internal import FabricVoIP
internal import Foundation
internal import os
internal import WebRTC

/// Everything one media session owns, in the engine's main-actor domain (ES 1.6.6): the peer connection and its
/// delegate bridge, the local tracks and their capture, the remote video tracks it renders, the renderers
/// attached to them, the power activity, the statistics sampler and the `call.setup` interval.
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
    let continuation: AsyncStream<CallMediaEvent>.Continuation
    /// Delivers bridge-style events (renderers, sampler, capture failures) to the engine's domain.
    let deliver: @Sendable (BridgeEvent) -> Void
    /// The reason the power activity is registered under.
    let powerReason: String

    /// Receive-only transceivers added for an offer, stopped again when the session answers instead.
    var offerTransceivers: [RTCRtpTransceiver]
    /// Retained remote video tracks, by receiver ID.
    private(set) var remoteVideo: [String: RTCVideoTrack] = [:]
    /// Renderers attached to every remote video track: the first-frame watcher, probes and call-window views.
    private var renderers: [any RTCVideoRenderer] = []
    /// Probes whose streams finish with the session.
    private var probes: [RemoteFrameProbe] = []
    /// The remote streams last reported.
    private var reportedStreams = RemoteStreams(audio: 0, video: 0)
    /// The ICE state last reported.
    private var reportedConnection = ReportedIceState.notReported
    /// The power activity, from ICE connected until release.
    private(set) var power = PowerActivity.idle
    /// The quality sampler.
    let sampler = StatisticsSampler()
    /// The `call.setup` interval.
    private var setup = SetupInterval.notStarted

    /// A session over a configured peer connection with its local media.
    init(
        id: MediaSessionID, peerConnection: RTCPeerConnection, bridge: DelegateBridge, local: LocalMedia,
        continuation: AsyncStream<CallMediaEvent>.Continuation, deliver: @escaping @Sendable (BridgeEvent) -> Void,
        powerReason: String, offerTransceivers: [RTCRtpTransceiver]
    ) {
        self.id = id
        self.peerConnection = peerConnection
        self.bridge = bridge
        self.local = local
        self.continuation = continuation
        self.deliver = deliver
        self.powerReason = powerReason
        self.offerTransceivers = offerTransceivers
        renderers = [FirstFrameWatcher(deliver: deliver)]
    }

    /// Whether the peer connection has an audio transceiver that is not stopped.
    var hasAudioTransceiver: Bool {
        peerConnection.transceivers.contains { $0.mediaType == .audio && !$0.isStopped }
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
        let video = reportedStreams.video > 0 || SendingMedia(sdp: peerConnection.localDescription?.sdp ?? "").video > 0
        power.begin(reason: powerReason, display: video ? .keepAwake : .mayDim)
        if reportedStreams.video == 0 {
            finishSetup()
        }
        continuation.yield(.remoteStreams(reportedStreams))
    }

    /// Retains new remote video tracks, attaches every renderer to them, and reports the remote streams the
    /// remote description sends when they changed.
    func refreshRemoteMedia() {
        for transceiver in peerConnection.transceivers where transceiver.mediaType == .video && !transceiver.isStopped {
            let receiver = transceiver.receiver
            guard remoteVideo[receiver.receiverId] == nil, let track = receiver.track as? RTCVideoTrack else {
                continue
            }
            remoteVideo[receiver.receiverId] = track
            for renderer in renderers {
                track.add(renderer)
            }
        }
        let sending = SendingMedia(sdp: peerConnection.remoteDescription?.sdp ?? "")
        let streams = RemoteStreams(audio: sending.audio, video: sending.video)
        guard streams != reportedStreams else {
            return
        }
        reportedStreams = streams
        continuation.yield(.remoteStreams(streams))
    }

    /// Attaches a renderer to every current and future remote video track.
    func attach(_ renderer: any RTCVideoRenderer) {
        renderers.append(renderer)
        for track in remoteVideo.values {
            track.add(renderer)
        }
    }

    /// Detaches a renderer the session no longer feeds.
    func detach(_ renderer: any RTCVideoRenderer) {
        renderers.removeAll { $0 === renderer }
        for track in remoteVideo.values {
            track.remove(renderer)
        }
    }

    /// Adds a frame probe, finished with the session.
    func attach(_ probe: RemoteFrameProbe) {
        probes.append(probe)
        attach(probe as any RTCVideoRenderer)
    }

    /// Releases everything: sampling, power, renderers and retained tracks, the peer connection, capture, and
    /// the event streams.
    func release() async {
        sampler.pause()
        power.end()
        for track in remoteVideo.values {
            for renderer in renderers {
                track.remove(renderer)
            }
        }
        remoteVideo = [:]
        renderers = []
        offerTransceivers = []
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

/// The `call.setup` signpost interval of one session.
private enum SetupInterval {
    /// No local description yet.
    case notStarted
    /// Begun at the first local description.
    case running(ActiveSignpost)
    /// Ended (first remote frame, connection without remote video, or release).
    case finished
}
