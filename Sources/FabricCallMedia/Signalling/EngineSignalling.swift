internal import FabricCore
internal import FabricProtocol
internal import FabricVoIP
internal import WebRTC

/// The one file where the engine reads signalling secrets (reveal allowlist, lint L5; ES 1.11): SDP and ICE
/// candidates out of `SignallingPayload` into WebRTC, and TURN passwords out of `IceCredential` into
/// `RTCIceServer`.
///
/// SDP carries `a=ice-pwd`, so it stays wrapped from the wire to this file and is wrapped again as soon as
/// WebRTC produces it. Nothing here logs; a rejected description surfaces as WebRTC's own error text in
/// `CallMediaFailure.negotiationFailed`, which callers log `.private`.
///
/// ```swift
/// let description = try EngineSignalling.webRTCDescription(offer)
/// let configuration = EngineSignalling.configuration(iceServers: request.iceServers)
/// ```
enum EngineSignalling {
    /// WebRTC's description for a remote offer or answer; a provisional answer maps to `prAnswer`, any other
    /// type WebRTC does not know fails negotiation.
    static func webRTCDescription(_ payload: SignallingPayload<SessionDescription>) throws(CallMediaFailure)
        -> RTCSessionDescription
    {
        let description = payload.revealForEngine()
        let type: RTCSdpType
        switch description.type {
        case .offer: type = .offer
        case .answer: type = .answer
        case .unknown(let raw) where raw == "pranswer": type = .prAnswer
        case .unknown: throw .negotiationFailed(EngineMessage("unsupported session description type"))
        }
        return RTCSessionDescription(type: type, sdp: description.sdp)
    }

    /// A description WebRTC created, wrapped for signalling.
    static func payload(_ description: RTCSessionDescription) -> SignallingPayload<SessionDescription> {
        let type: SessionDescriptionType =
            switch description.type {
            case .offer: .offer
            case .answer: .answer
            case .prAnswer: .unknown("pranswer")
            case .rollback: .unknown("rollback")
            @unknown default: .unknown(RTCSessionDescription.string(for: description.type))
            }
        return SignallingPayload(SessionDescription(type: type, sdp: description.sdp))
    }

    /// WebRTC's candidate for one remote candidate: the end-of-candidates marker and a candidate naming no
    /// media section are reported as such, not handed to WebRTC.
    static func remoteCandidate(_ payload: SignallingPayload<IceCandidate>) -> RemoteCandidate {
        let candidate = payload.revealForEngine()
        guard !candidate.candidate.isEmpty else {
            return .endOfCandidates
        }
        let line = candidate.candidate.hasPrefix("a=") ? String(candidate.candidate.dropFirst(2)) : candidate.candidate
        let index = candidate.sdpMLineIndex.flatMap { Int32(exactly: $0) }
        guard index != nil || candidate.sdpMid != nil else {
            return .unplaceable
        }
        return .candidate(RTCIceCandidate(sdp: line, sdpMLineIndex: index ?? 0, sdpMid: candidate.sdpMid))
    }

    /// The peer-connection configuration for these ICE servers: unified plan, one bundled transport, candidates
    /// gathered once (Fabric restarts ICE explicitly through `m.call.negotiate`, ES 1.6.4), with WebRTC's own ICE timings
    /// unless `timing` asks for prompt ones.
    static func configuration(iceServers: [IceServer], timing: IceTiming = .webRTCDefaults) -> RTCConfiguration {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        configuration.continualGatheringPolicy = .gatherOnce
        configuration.iceServers = iceServers.map(webRTCServer)
        switch timing {
        case .webRTCDefaults:
            break
        case .prompt:
            configuration.iceConnectionReceivingTimeout = 1_000
            configuration.iceCheckIntervalStrongConnectivity = 250
            configuration.iceUnwritableTimeout = 1_000
            configuration.iceUnwritableMinChecks = 3
        }
        return configuration
    }

    /// The WebRTC entries of `servers`, for a peer connection's new configuration.
    static func webRTCServers(_ servers: [IceServer]) -> [RTCIceServer] {
        servers.map(webRTCServer)
    }

    /// One validated ICE server entry; the TURN password is revealed here and nowhere else.
    private static func webRTCServer(_ server: IceServer) -> RTCIceServer {
        let urls = server.uris.map(\.description)
        switch server.credential {
        case .none:
            return RTCIceServer(urlStrings: urls)
        case .turn(let credential):
            return RTCIceServer(
                urlStrings: urls, username: credential.username,
                credential: credential.password.revealForAuthentication())
        }
    }
}

/// A remote candidate as WebRTC takes it.
enum RemoteCandidate {
    /// A candidate to add.
    case candidate(RTCIceCandidate)
    /// The end-of-candidates marker: remote gathering is complete.
    case endOfCandidates
    /// Neither `sdpMid` nor a representable `sdpMLineIndex`: no media section to add it to.
    case unplaceable
}
