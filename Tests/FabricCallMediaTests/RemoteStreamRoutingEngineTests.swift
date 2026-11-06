@testable import FabricCallMedia
import FabricCore
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Foundation
import Testing
import WebRTC

/// The engine routes the remote tracks of an applied offer by the peer's stream metadata, over real WebRTC without a
/// network or a device (ES 1.6.6, spec "Streams"): the offer comes from a WebRTC peer connection built here whose
/// send-only transceivers name their streams, so the remote tracks exist as soon as the offer is applied.
///
/// What a view draws is read from WebRTC itself: the renderers each retained remote video track has registered
/// (`FedRenderers`), with a recording renderer attached to the camera's view and another to the screen's view as the
/// call window attaches its views, so a track left feeding a view it was moved off is seen, not only the plan.
@MainActor
@Suite struct RemoteStreamRoutingEngineTests {
    /// Receive-only audio and no video: the engine captures nothing.
    private static let listenOnly = CapturePlan(audio: .receiveOnly, video: .none)

    /// The camera stream's video feeds the camera's view (the call window's view and the first-frame watcher) and the
    /// screen stream's video the screen's view, the extra stream's video feeds none and its audio is disabled; a later
    /// `video_muted` on the screen takes its track off the screen's view while its audio stays enabled.
    @Test func appliedOfferFeedsEachViewOnlyItsOwnStream() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let peer = try OfferingPeer(factory: engine.ensureFactory(), streams: [("cam", .audio), ("cam", .video), ("screen", .audio), ("screen", .video), ("extra", .audio), ("extra", .video)])
        let offer = try await peer.offer()
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        let views = try ViewRenderers.attachedBeforeTheAnswer(to: engine.live(session))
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
        try views.attachScreenAfterTheAnswer(to: engine.live(session))
        let first = try Self.observe(engine, session, offer: offer, views: views)
        await engine.describeRemoteStreams(session, muted)
        let second = try Self.observe(engine, session, offer: offer, views: views)
        await engine.end(session)
        peer.close()

        // Assert
        #expect(first.feeds == ["cam": [.cameraView, .firstFrameWatcher], "screen": [.screenView], "extra": []])
        #expect(first.playing == ["cam": true, "screen": true, "extra": false])
        #expect(second.feeds == ["cam": [.cameraView, .firstFrameWatcher], "screen": [], "extra": []])
        #expect(second.playing == ["cam": true, "screen": true, "extra": false])
        #expect(second.media == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .present(audio: .playing, video: .muted)))
    }

    /// A stream first drawn as the camera, because the peer had not described its streams, that the peer then
    /// describes as `m.screenshare` leaves the camera's view and feeds only the screen's view, while the stream it
    /// describes as `m.usermedia` takes the camera's view: a shared screen never draws in the camera's view.
    @Test func streamRedescribedAsTheScreenLeavesTheCameraView() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let peer = try OfferingPeer(factory: engine.ensureFactory(), streams: [("first", .audio), ("first", .video), ("second", .audio), ("second", .video)])
        let offer = try await peer.offer()
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        let views = try ViewRenderers.attachedBeforeTheAnswer(to: engine.live(session))
        _ = try await engine.answer(session, SignallingPayload(SessionDescription(type: .offer, sdp: offer)))
        try views.attachScreenAfterTheAnswer(to: engine.live(session))
        let before = try Self.observe(engine, session, offer: offer, views: views)
        let swapped = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("first"), purpose: .screenShare, audio: .unmuted, video: .unmuted),
            DescribedStream(id: MediaStreamID("second"), purpose: .userMedia, audio: .unmuted, video: .unmuted),
        ])

        // Act
        await engine.describeRemoteStreams(session, swapped)
        let after = try Self.observe(engine, session, offer: offer, views: views)
        await engine.end(session)
        peer.close()

        // Assert
        #expect(before.feeds == ["first": [.cameraView, .firstFrameWatcher], "second": []])
        #expect(after.feeds == ["first": [.screenView], "second": [.cameraView, .firstFrameWatcher]])
        #expect(after.playing == ["first": true, "second": true])
    }

    /// A peer that does not describe its streams, as the aiortc peer of the calls suite: its first stream's video
    /// feeds the camera's view, where the first-frame watcher and the frame probes are, and its audio plays; its second
    /// stream feeds no view and its audio is disabled.
    @Test func peerWithoutMetadataHasItsFirstStreamDrawnAsTheCamera() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let peer = try OfferingPeer(factory: engine.ensureFactory(), streams: [("first", .audio), ("first", .video), ("second", .audio), ("second", .video)])
        let offer = try await peer.offer()
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        let views = try ViewRenderers.attachedBeforeTheAnswer(to: engine.live(session))

        // Act
        _ = try await engine.answer(session, SignallingPayload(SessionDescription(type: .offer, sdp: offer)))
        try views.attachScreenAfterTheAnswer(to: engine.live(session))
        let observed = try Self.observe(engine, session, offer: offer, views: views)
        await engine.end(session)
        peer.close()

        // Assert
        #expect(observed.feeds == ["first": [.cameraView, .firstFrameWatcher], "second": []])
        #expect(observed.playing == ["first": true, "second": false])
        #expect(observed.media == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .absent))
    }

    /// A Fabric offer labels its tracks with the stream the capture plan describes.
    @Test func offerLabelsItsTracksWithThePlansStream() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))))

        // Act
        let offer = try await engine.makeOffer(session, .none)
        await engine.end(session)

        // Assert
        let sections = RemoteSections(sdp: offer.revealForEngine().sdp).sections
        #expect(sections.filter { $0.kind == .video }.map(\.stream) == [.stream(LocalStream.userMediaID)])
    }

    /// The renderers each stream's retained video track feeds, as WebRTC holds them, and whether each remote audio
    /// track is enabled, by stream.
    private static func observe(_ engine: WebRTCCallEngine, _ session: MediaSessionID, offer: String, views: ViewRenderers) throws -> Observed {
        let media = try engine.live(session)
        let streams = Dictionary(
            uniqueKeysWithValues: RemoteSections(sdp: offer).sections.compactMap { section -> (String, String)? in
                guard case .stream(let id) = section.stream else {
                    return nil
                }
                return (section.mid, id.rawValue)
            })
        var feeds: [String: Set<FedRenderer>] = [:]
        var playing: [String: Bool] = [:]
        for transceiver in media.peerConnection.transceivers {
            guard let stream = streams[transceiver.mid] else {
                continue
            }
            switch transceiver.mediaType {
            case .video:
                let retained = try #require(media.remoteVideo[transceiver.receiver.receiverId])
                feeds[stream] = Set(try FedRenderers.of(retained.track).map(views.name))
            case .audio:
                playing[stream] = transceiver.receiver.track?.isEnabled
            case .data, .unsupported, .any:
                continue
            @unknown default:
                continue
            }
        }
        return Observed(feeds: feeds, playing: playing, media: media.routing.media)
    }
}

/// What the routing test observed.
private struct Observed {
    /// The renderers each stream's video track feeds.
    let feeds: [String: Set<FedRenderer>]
    /// Whether each stream's audio track is enabled.
    let playing: [String: Bool]
    /// The summary the engine reports.
    let media: RemoteMedia
}

/// A renderer a remote video track feeds, by what it stands for.
private enum FedRenderer: Hashable {
    /// The recording renderer attached to the camera's view, standing in for the call window's camera view.
    case cameraView
    /// The recording renderer attached to the screen's view.
    case screenView
    /// The session's first-frame watcher, which belongs to the camera's view.
    case firstFrameWatcher
    /// Any other renderer: none should be attached in these tests.
    case unexpected
}

/// The recording renderers of the camera's and the screen's view. The camera's is attached before the answer, so the
/// tracks the answer creates take it on; the screen's after it, so the tracks already routed to that view take it on.
@MainActor
private final class ViewRenderers {
    /// Stands in for the call window's camera view.
    let camera = RecordingRenderer()
    /// Stands in for the call window's screen view.
    let screen = RecordingRenderer()

    /// Attaches the camera's renderer to `media`'s camera view.
    static func attachedBeforeTheAnswer(to media: MediaSession) -> ViewRenderers {
        let views = ViewRenderers()
        media.attach(views.camera, to: .userMedia)
        return views
    }

    /// Attaches the screen's renderer to `media`'s screen view.
    func attachScreenAfterTheAnswer(to media: MediaSession) {
        media.attach(screen, to: .screenShare)
    }

    /// What `renderer` stands for.
    func name(_ renderer: AnyObject) -> FedRenderer {
        if renderer === camera {
            .cameraView
        } else if renderer === screen {
            .screenView
        } else if renderer is FirstFrameWatcher {
            .firstFrameWatcher
        } else {
            .unexpected
        }
    }
}

/// A renderer that draws nothing; the tests ask WebRTC which tracks feed it.
private final class RecordingRenderer: NSObject, RTCVideoRenderer {
    /// Sizes do not matter.
    func setSize(_ size: CGSize) {}

    /// Frames do not matter: no frame flows without a network.
    func renderFrame(_ frame: RTCVideoFrame?) {}
}

/// The renderers a video track has registered with WebRTC (`addRenderer:` keeps an adapter per renderer in the track
/// wrapper's `_adapters`, and `removeRenderer:` drops it), read through key-value coding because WebRTC exposes no
/// list. A WebRTC build without that list stops the test with an undefined-key exception rather than reading as
/// "feeds nothing".
private enum FedRenderers {
    /// The renderers `track` feeds.
    static func of(_ track: RTCVideoTrack) throws -> [AnyObject] {
        let adapters = try #require(track.value(forKey: "adapters") as? [NSObject])
        return try adapters.map { adapter in
            try #require(adapter.value(forKey: "videoRenderer") as AnyObject?)
        }
    }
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
