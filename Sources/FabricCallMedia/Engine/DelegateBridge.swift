internal import FabricProtocol
package import FabricVoIP
internal import Foundation
internal import Synchronization
internal import WebRTC

/// WebRTC's peer-connection delegate, turned into `Sendable` events for the engine's domain (ES 1.6.6, E2).
///
/// WebRTC calls the delegate on its own signalling thread. The bridge's only state is the delivery closure the
/// engine gave it, so it is `Sendable` without any unchecked conformance; each callback extracts plain values
/// (a candidate's line, mid and index; a state) while it still holds the WebRTC objects, and hands the event on.
/// The engine's closure re-enqueues it on the main queue, where the session that owns the peer connection
/// applies it, so events keep WebRTC's order.
///
/// The peer connection holds its delegate weakly; the session retains the bridge for as long as it lives.
final class DelegateBridge: NSObject, RTCPeerConnectionDelegate, Sendable {
    /// Hands an event to the engine's domain.
    private let deliver: @Sendable (BridgeEvent) -> Void

    /// A bridge delivering through `deliver`.
    init(deliver: @escaping @Sendable (BridgeEvent) -> Void) {
        self.deliver = deliver
    }

    /// Signalling states are driven by the engine's own calls; nothing to report.
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}

    /// Plan B stream callback; unified plan reports receivers instead.
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}

    /// Plan B stream callback; unified plan reports receivers instead.
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}

    /// Renegotiation is decided by the session machine (`m.call.negotiate`), never by this callback.
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    /// Reports the ICE connection state.
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        deliver(.connection(PeerIceState(newState)))
    }

    /// Reports the end of local gathering.
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        if newState == .complete {
            deliver(.gatheringComplete)
        }
    }

    /// Wraps a gathered candidate for signalling at once.
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let wire = IceCandidate(
            candidate: candidate.sdp, sdpMid: candidate.sdpMid, sdpMLineIndex: Int64(candidate.sdpMLineIndex))
        deliver(.localCandidate(SignallingPayload(wire)))
    }

    /// Candidate removal is a continual-gathering feature, which Fabric does not enable.
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    /// Calls open no data channels.
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    /// A remote track appeared: the engine retains it and recounts the remote streams.
    func peerConnection(
        _ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]
    ) {
        deliver(.receiversChanged)
    }

    /// A remote track went away.
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove rtpReceiver: RTCRtpReceiver) {
        deliver(.receiversChanged)
    }

    /// A transceiver started receiving after a renegotiation.
    func peerConnection(_ peerConnection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver) {
        deliver(.receiversChanged)
    }
}

/// What the bridge, the renderers and the statistics sampler report to the engine's domain.
enum BridgeEvent: Sendable {
    /// A local candidate, already wrapped.
    case localCandidate(SignallingPayload<IceCandidate>)
    /// Local gathering finished.
    case gatheringComplete
    /// The ICE connection state changed.
    case connection(PeerIceState)
    /// Remote receivers were added, removed or started receiving.
    case receiversChanged
    /// The first decoded frame of a remote video track was rendered.
    case firstRemoteFrame
    /// A statistics sample.
    case stats(CallQuality)
    /// A capture device failed after the session started.
    case captureFailed(CallMediaFailure)
    /// The screen capture of a call placed by sharing stopped on its own.
    case screenShareStopped
}

/// WebRTC's ICE connection states, as the bridge copies them.
enum PeerIceState: Sendable, Equatable {
    /// Gathering has not produced pairs yet.
    case new
    /// Checking pairs.
    case checking
    /// A pair works.
    case connected
    /// Checking finished with a working pair.
    case completed
    /// Lost connectivity.
    case disconnected
    /// No pair works.
    case failed
    /// The connection was closed.
    case closed

    /// The state of a WebRTC value; an unknown future state reads as checking, the least committal one.
    init(_ state: RTCIceConnectionState) {
        switch state {
        case .new: self = .new
        case .checking: self = .checking
        case .connected: self = .connected
        case .completed: self = .completed
        case .disconnected: self = .disconnected
        case .failed: self = .failed
        case .closed: self = .closed
        case .count: self = .checking
        @unknown default: self = .checking
        }
    }

    /// The state the session machine reads, or none for `new`, which it does not distinguish.
    var reported: ReportedIceState {
        switch self {
        case .new: .notReported
        case .checking: .reported(.checking)
        case .connected, .completed: .reported(.connected)
        case .disconnected: .reported(.disconnected)
        case .failed: .reported(.failed)
        case .closed: .reported(.closed)
        }
    }
}

/// Whether an ICE state change is reported to the session machine.
enum ReportedIceState: Sendable, Equatable {
    /// Not reported (`new`).
    case notReported
    /// Reported as this state.
    case reported(IceConnectionState)
}

/// A renderer that reports the first frame of the remote video tracks it is attached to, which ends the
/// `call.setup` interval (ES-B17: invite sent to first remote frame).
final class FirstFrameWatcher: NSObject, RTCVideoRenderer, Sendable {
    /// Hands the event to the engine's domain.
    private let deliver: @Sendable (BridgeEvent) -> Void
    /// Whether the first frame was reported.
    private let reported = Mutex(FrameReport.waiting)

    /// A watcher delivering through `deliver`.
    init(deliver: @escaping @Sendable (BridgeEvent) -> Void) {
        self.deliver = deliver
    }

    /// Frame sizes do not matter to the watcher.
    func setSize(_ size: CGSize) {}

    /// Reports the first non-empty frame once.
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard frame != nil else {
            return
        }
        let first = reported.withLock { state -> Bool in
            defer { state = .reported }
            return state == .waiting
        }
        if first {
            deliver(.firstRemoteFrame)
        }
    }
}

/// Whether a watcher has seen its first frame.
private enum FrameReport: Sendable, Equatable {
    /// No frame yet.
    case waiting
    /// The first frame was reported.
    case reported
}
