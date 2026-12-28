import FabricCore
import FabricProtocol
import FabricVoIP
import Testing

/// Mute chosen before a call connects is kept: while an outgoing call is prepared and while an answer is made, the
/// capture is told once it exists and the invite or answer describes the muted microphone, so the microphone is not
/// live when the call connects. Each order is forced with the fake engine holding the capture's creation in flight.
@Suite struct MuteBeforeConnectTests {
    /// The room of every test.
    private let room = TestIDs.room("mute")

    @Test func aQueuedMicrophoneToggleCannotUnmuteTheNextCallInTheRoom() async throws {
        let harness = SessionHarness()
        let registry = harness.registry
        let first = try await registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await registry.hangUp(in: room)
        let second = try await registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await registry.toggleMicrophone(in: second)
        await registry.toggleMicrophone(in: first)
        await harness.advance(.milliseconds(200))
        guard case .inviting(let invite) = await harness.phase(in: room) else {
            Issue.record("The replacement call should be ringing")
            return
        }
        #expect(invite.mute.microphone == .muted)
    }

    /// Mute is chosen while the capture of an outgoing call is still being created: the capture is muted once it
    /// exists, the invite describes the microphone as muted and the ringing call reads muted.
    @Test func muteWhilePreparingAnOutgoingCallReachesTheCaptureAndTheInvite() async throws {
        let harness = SessionHarness()
        harness.engine.holdNextPrepare()
        let room = room
        let registry = harness.registry
        let starting = Task {
            try await registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        }
        await harness.engine.parked()

        await registry.setMute(.microphone, .muted, in: room)
        harness.engine.releaseParked()
        _ = try await starting.value
        await harness.advance(.milliseconds(200))
        let phase = await harness.phase(in: room)

        let operations = harness.engine.operations
        let prepared = operations.firstIndex(of: .prepare(ConnectedCalls.media))
        let muted = operations.firstIndex(of: .setMute(ConnectedCalls.media, .microphone, .muted))
        #expect(prepared != nil && muted != nil && (prepared ?? 0) < (muted ?? 0), "\(operations)")
        guard case .invite(_, _, _, let streams) = harness.sender.last("m.call.invite").signal.kind else {
            Issue.record("no invite was sent")
            return
        }
        #expect(streams.map(\.audio) == [.muted])
        guard case .inviting(let invite) = phase else {
            Issue.record("the call is not ringing: \(String(describing: phase))")
            return
        }
        #expect(invite.mute.microphone == .muted)
    }

    /// Mute is chosen while the capture of an answer is still being created: the capture is muted once it exists, the
    /// answer describes the microphone as muted and the connecting call reads muted.
    @Test func muteWhileAnsweringReachesTheCaptureAndTheAnswer() async throws {
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        harness.engine.holdNextPrepare()
        let room = room
        let registry = harness.registry
        let answering = Task { await registry.answer(in: room, capture: SessionHarness.capture) }
        await harness.engine.parked()

        await registry.setMute(.microphone, .muted, in: room)
        harness.engine.releaseParked()
        await answering.value
        await harness.advance(.milliseconds(200))
        let phase = await harness.phase(in: room)

        #expect(harness.engine.operations.contains(.setMute(ConnectedCalls.media, .microphone, .muted)), "\(harness.engine.operations)")
        guard case .answer(_, let streams) = harness.sender.last("m.call.answer").signal.kind else {
            Issue.record("no answer was sent")
            return
        }
        #expect(streams.map(\.audio) == [.muted])
        guard case .connecting(let party, _) = phase else {
            Issue.record("the call is not connecting: \(String(describing: phase))")
            return
        }
        #expect(party.mute.microphone == .muted)
    }
}
