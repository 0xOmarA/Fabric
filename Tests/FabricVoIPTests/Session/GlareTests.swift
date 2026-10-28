import FabricCore
import FabricProtocol
import FabricVoIP
import Testing

/// The spec's glare rule (ES 1.6.4, V6) between this device's call and the peer's invite in the same room.
@Suite struct GlareTests {
    /// The room every test uses.
    private let room = TestIDs.room("glare")

    /// While the own offer is still being prepared, the peer's invite wins: nothing is sent for the own call,
    /// and the prepared media session answers the incoming offer.
    @Test func incomingInviteWhilePreparingWinsAndReusesTheMedia() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)

        // Act
        await harness.remote("m.call.invite", CallContent.invite("~peer", party: "BOBPARTY"), in: room)
        let phase = await harness.phase(in: room)
        let sessions = await harness.registry.sessions()

        // Assert
        #expect(harness.sender.submissions.isEmpty)
        #expect(sessions.map(\.call.call.rawValue) == ["~peer"])
        #expect(harness.engine.requests.count == 1)
        #expect(harness.engine.operations.contains(.answer(MediaSessionID(1))))
        guard case .answering(let invite, .gathering(let media, _, _), _) = phase else {
            Issue.record("expected answering with a gathered answer, got \(String(describing: phase))")
            return
        }
        #expect(invite.caller.user == SessionHarness.bob)
        #expect(media == MediaSessionID(1))
    }

    /// Once the own invite is out, a peer invite with a lesser call ID wins: the own call is hung up and the
    /// peer's is answered with the same media session.
    @Test func lesserIncomingCallIdWinsOnceTheInviteIsOut() async throws {
        // Arrange
        let harness = SessionHarness()
        let own = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.remote("m.call.invite", CallContent.invite("0", party: "BOBPARTY"), in: room)
        await harness.advance(.milliseconds(200))
        let phase = await harness.phase(in: room)

        // Assert
        #expect(harness.sender.types == ["m.call.invite", "m.call.hangup", "m.call.answer"])
        #expect(harness.sender.submissions[1].signal.call == own)
        #expect(harness.sender.submissions[1].signal.kind == .hangup(.userHangup))
        #expect(harness.sender.submissions[2].signal.call.call.rawValue == "0")
        #expect(harness.engine.requests.count == 1)
        #expect(phase.isConnecting)
    }

    /// A peer invite with a greater call ID loses: this device keeps inviting and sends nothing more.
    @Test func greaterIncomingCallIdLosesOnceTheInviteIsOut() async throws {
        // Arrange
        let harness = SessionHarness()
        let own = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.remote("m.call.invite", CallContent.invite("~peer", party: "BOBPARTY"), in: room)
        let sessions = await harness.registry.sessions()

        // Assert
        #expect(harness.sender.types == ["m.call.invite"])
        #expect(sessions.map(\.call) == [own])
        #expect(sessions.first?.phase.mediaSession == MediaSessionID(1))
    }
}
