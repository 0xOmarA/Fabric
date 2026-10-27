import FabricCore
import FabricProtocol
import FabricUI
import FabricVoIP
import Testing

/// The answer to a ringing invite through `RegistryCallActions` over the real session registry (CR-W14-17 (5)): a call
/// placed by sharing is answered with the microphone and no camera, a video call with the pinned camera.
@MainActor
@Suite struct CallPlacedBySharingAnswerTests {
    /// The camera the user pinned.
    nonisolated private static let pinned = CameraChoice.pinned(uniqueID: "camera-7")

    /// An invite whose metadata lists only an `m.screenshare` stream is answered with one `m.usermedia` stream of the
    /// microphone and no camera; the same video offer described as `m.usermedia` is answered with the pinned camera.
    @Test(arguments: [
        AnswerCase(purpose: .screenShare, plan: CapturePlan(audio: .microphone, video: .none)),
        AnswerCase(purpose: .userMedia, plan: CapturePlan(audio: .microphone, video: .camera(pinned))),
    ])
    func ringingInviteIsAnsweredByHowItWasPlaced(_ answer: AnswerCase) async throws {
        // Arrange
        let engine = ScriptedEngine()
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: engine, sender: SilentSender(), iceServers: NoIceServers(), time: .system)
        let devices = CallDeviceChoice(camera: Self.pinned)
        let room = CallIDs.room("shared")
        await registry.receive(Self.invite(describing: answer.purpose), in: room, age: .unknown(.notReportedByServer))

        // Act
        await RegistryCallActions(registry: registry, devices: devices).answer(in: room)

        // Assert
        #expect(engine.plans == [answer.plan])
        await registry.hangUp(in: room)
    }

    /// Alice's video invite whose one stream is described with `purpose`.
    private static func invite(describing purpose: StreamPurpose) -> CallSignal {
        let sdp =
            "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
            + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:1\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("alice-stream"), purpose: purpose, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: CallIDs.call("shared-call"), sender: CallParty(user: CallIDs.user("alice"), party: Self.party),
            level: .current,
            kind: .invite(InviteSignal(offer: offer, lifetime: .seconds(60), target: .anyMember, media: offer.offeredMedia, streams: streams)))
    }

    /// Alice's party.
    private static var party: CallPartyID? {
        try? CallPartyID("ALICEPARTY")
    }
}

/// One ringing invite and the plan it must be answered with.
struct AnswerCase: Sendable, CustomTestStringConvertible {
    /// The purpose its one stream is described with.
    let purpose: StreamPurpose
    /// The capture plan of the answer.
    let plan: CapturePlan

    /// The purpose, for the test report.
    var testDescription: String { purpose.wireValue }
}
