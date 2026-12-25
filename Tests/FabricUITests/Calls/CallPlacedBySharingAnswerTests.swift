import FabricCore
import FabricProtocol
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// The answer to a ringing invite through `RegistryCallActions` over the real session registry (CR-W14-17 (5)): a call
/// placed by sharing is answered with the microphone and no camera, a video call with the pinned camera.
@MainActor
@Suite struct CallPlacedBySharingAnswerTests {
    nonisolated private static let pinned = CameraChoice.pinned(uniqueID: "camera-7")

    /// An invite whose metadata lists only an `m.screenshare` stream is answered with one `m.usermedia` stream of the
    /// microphone and no camera; the same video offer described as `m.usermedia`, or as an `m.usermedia` and an
    /// `m.screenshare` stream (a video call that shares a screen too), is answered with the pinned camera.
    @Test(arguments: [
        AnswerCase(purposes: [.screenShare], plan: CapturePlan(audio: .microphone, video: .none)),
        AnswerCase(purposes: [.userMedia], plan: CapturePlan(audio: .microphone, video: .camera(pinned))),
        AnswerCase(purposes: [.userMedia, .screenShare], plan: CapturePlan(audio: .microphone, video: .camera(pinned))),
    ])
    func ringingInviteIsAnsweredByHowItWasPlaced(_ answer: AnswerCase) async throws {
        let engine = ScriptedEngine()
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: engine, sender: SilentSender(), iceServers: NoIceServers(),
            time: ManualTimeSource().timeSource)
        let devices = CallDeviceChoice(camera: Self.pinned)
        let room = CallIDs.room("shared")
        await registry.receive(
            Self.invite(describing: answer.purposes), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero,
            joinRule: .notPublic)

        let actions = RegistryCallActions(registry: registry, devices: devices)
        await actions.answer(CallKey(room: room, call: CallIDs.call("old-call")), withCamera: true)
        #expect(engine.plans.isEmpty)
        await actions.answer(CallKey(room: room, call: CallIDs.call("shared-call")), withCamera: true)

        #expect(engine.plans == [answer.plan])
        await registry.hangUp(in: room)
    }

    /// Alice's video invite describing one stream per entry of `purposes`, in order.
    private static func invite(describing purposes: [StreamPurpose]) -> CallSignal {
        let sdp =
            "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
            + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:1\r\na=sendrecv\r\n"
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
        let streams = RemoteStreamDescription.described(
            purposes.enumerated().map { index, purpose in
                DescribedStream(id: MediaStreamID("alice-stream-\(index)"), purpose: purpose, audio: .unmuted, video: .unmuted)
            })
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
    /// The purposes its streams are described with, one stream each.
    let purposes: [StreamPurpose]
    let plan: CapturePlan

    /// The purposes, for the test report.
    var testDescription: String { purposes.map(\.wireValue).joined(separator: " + ") }
}
