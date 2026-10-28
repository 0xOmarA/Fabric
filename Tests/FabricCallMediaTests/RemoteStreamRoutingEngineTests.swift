@testable import FabricCallMedia
import FabricProtocol
import FabricVoIP
import Testing
import WebRTC

/// The engine routes the remote tracks of an applied offer by the peer's stream metadata, over real WebRTC without a
/// network or a device (ES 1.6.6, spec "Streams"): the offer comes from a WebRTC peer connection built here whose
/// send-only transceivers name their streams, so the remote tracks exist as soon as the offer is applied.
@MainActor
@Suite struct RemoteStreamRoutingEngineTests {
    /// Receive-only audio and no video: the engine captures nothing.
    private static let listenOnly = CapturePlan(audio: .receiveOnly, video: .none)

    /// The camera stream's video feeds the camera's view and the screen stream's video the screen's view, the extra
    /// stream's video feeds none and its audio is disabled; a later `video_muted` on the screen stops feeding the
    /// screen's view while its audio stays enabled.
    @Test func appliedOfferFeedsEachViewOnlyItsOwnStream() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated)
        let peer = try OfferingPeer(factory: engine.ensureFactory(), streams: [("cam", .audio), ("cam", .video), ("screen", .audio), ("screen", .video), ("extra", .audio), ("extra", .video)])
        let offer = try await peer.offer()
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        let described = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("cam"), purpose: .userMedia, audio: .unmuted, video: .unmuted),
            DescribedStream(id: MediaStreamID("screen"), purpose: .screenShare, audio: .unmuted, video: .unmuted),
        ])
        let muted = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("cam"), purpose: .userMedia, audio: .unmuted, video: .unmuted),
            DescribedStream(id: MediaStreamID("screen"), purpose: .screenShare, audio: .unmuted, video: .muted),
        ])

        // Act
        await engine.describeRemoteStreams(session, described)
        _ = try await engine.answer(session, SignallingPayload(SessionDescription(type: .offer, sdp: offer)))
        let first = try Self.observe(engine, session, offer: offer)
        await engine.describeRemoteStreams(session, muted)
        let second = try Self.observe(engine, session, offer: offer)
        await engine.end(session)
        peer.close()

        // Assert
        #expect(first.views == ["cam": .userMedia, "screen": .screenShare])
        #expect(first.playing == ["cam": true, "screen": true, "extra": false])
        #expect(second.views == ["cam": .userMedia])
        #expect(second.playing == ["cam": true, "screen": true, "extra": false])
        #expect(second.media == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .present(audio: .playing, video: .muted)))
    }

    /// A peer that does not describe its streams, as the aiortc peer of the calls suite: its first stream's video
    /// feeds the camera's view, where the first-frame watcher and the frame probes are, and its audio plays; its second
    /// stream feeds no view and its audio is disabled.
    @Test func peerWithoutMetadataHasItsFirstStreamDrawnAsTheCamera() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated)
        let peer = try OfferingPeer(factory: engine.ensureFactory(), streams: [("first", .audio), ("first", .video), ("second", .audio), ("second", .video)])
        let offer = try await peer.offer()
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))

        // Act
        _ = try await engine.answer(session, SignallingPayload(SessionDescription(type: .offer, sdp: offer)))
        let observed = try Self.observe(engine, session, offer: offer)
        await engine.end(session)
        peer.close()

        // Assert
        #expect(observed.views == ["first": .userMedia])
        #expect(observed.playing == ["first": true, "second": false])
        #expect(observed.media == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .absent))
    }

    /// A Fabric offer labels its tracks with the stream the capture plan describes.
    @Test func offerLabelsItsTracksWithThePlansStream() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))))

        // Act
        let offer = try await engine.makeOffer(session, .none)
        await engine.end(session)

        // Assert
        let sections = RemoteSections(sdp: offer.revealForEngine().sdp).sections
        #expect(sections.filter { $0.kind == .video }.map(\.stream) == [.stream(LocalStream.userMediaID)])
    }

    /// The views the session's remote video feeds and whether each remote audio track is enabled, by stream.
    private static func observe(_ engine: WebRTCCallEngine, _ session: MediaSessionID, offer: String) throws -> Observed {
        let media = try engine.live(session)
        let streams = Dictionary(
            uniqueKeysWithValues: RemoteSections(sdp: offer).sections.compactMap { section -> (String, String)? in
                guard case .stream(let id) = section.stream else {
                    return nil
                }
                return (section.mid, id.rawValue)
            })
        var views: [String: RemoteVideoPurpose] = [:]
        for (mid, view) in media.drawnViews {
            if let stream = streams[mid] {
                views[stream] = view
            }
        }
        var playing: [String: Bool] = [:]
        for transceiver in media.peerConnection.transceivers where transceiver.mediaType == .audio {
            if let stream = streams[transceiver.mid], let track = transceiver.receiver.track {
                playing[stream] = track.isEnabled
            }
        }
        return Observed(views: views, playing: playing, media: media.routing.media)
    }
}

/// What the routing test observed.
private struct Observed {
    /// The view each stream's video feeds.
    let views: [String: RemoteVideoPurpose]
    /// Whether each stream's audio track is enabled.
    let playing: [String: Bool]
    /// The summary the engine reports.
    let media: RemoteMedia
}

/// A WebRTC peer connection whose send-only transceivers name their streams, standing in for a peer that sends
/// several streams; its transceivers have no tracks, so nothing is captured and no device is touched.
@MainActor
private final class OfferingPeer {
    /// The connection.
    private let connection: RTCPeerConnection

    /// A peer on `factory` with one send-only transceiver per `(stream, kind)`, in order.
    init(factory: RTCPeerConnectionFactory, streams: [(String, RTCRtpMediaType)]) throws {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        guard
            let connection = factory.peerConnection(
                with: configuration, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil),
                delegate: nil)
        else {
            throw PeerSetupFailure.noConnection
        }
        self.connection = connection
        for (stream, kind) in streams {
            let sending = RTCRtpTransceiverInit()
            sending.direction = .sendOnly
            sending.streamIds = [stream]
            guard connection.addTransceiver(of: kind, init: sending) != nil else {
                throw PeerSetupFailure.noTransceiver
            }
        }
    }

    /// Its offer's SDP.
    func offer() async throws -> String {
        try await connection.offer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)).sdp
    }

    /// Closes the connection.
    func close() {
        connection.close()
    }
}

/// Why the offering peer could not be built.
private enum PeerSetupFailure: Error {
    /// WebRTC returned no peer connection.
    case noConnection
    /// WebRTC refused a transceiver.
    case noTransceiver
}
