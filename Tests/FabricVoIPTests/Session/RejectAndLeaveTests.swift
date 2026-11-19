import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Rejects are selected like answers (spec `m.call.reject`; R147), and the other party leaving or being banned ends the
/// call as a hangup (spec "Behaviour on Room Leave"; R150).
@Suite struct RejectAndLeaveTests {
    /// The room of every test.
    private let room = TestIDs.room("reject")

    /// Bob's device BOBONE rejects the account's invite: the caller sends `m.call.select_answer` naming BOBONE before
    /// the call ends as rejected, so a device of Bob's that already answered stops, and the media is released.
    @Test func rejectIsSelectedBeforeTheCallEnds() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.remote("m.call.reject", CallContent.reject(call.call.rawValue, party: "BOBONE"), in: room)
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(harness.sender.types == ["m.call.invite", "m.call.select_answer"])
        #expect(harness.sender.last("m.call.select_answer").signal.kind == .selectAnswer(TestIDs.party("BOBONE")))
        #expect(outcome == .rejected)
        #expect(harness.engine.live.isEmpty)
    }

    /// End pressed after Answer and before the answer went out (its media still being prepared): the call is declined
    /// with `m.call.reject`, as while it rang, so the caller stops the account's other devices ringing. Before, a hangup
    /// went out, which no other device takes for a reject, so they rang on until the invite's lifetime.
    @Test func endBeforeTheAnswerWentOutRejects() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        let answering = await harness.phase(in: room)

        // Act
        await harness.registry.hangUp(in: room)
        await harness.advance(.milliseconds(200))
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(answering.map { if case .answering = $0 { true } else { false } } == true)
        #expect(harness.sender.types == ["m.call.reject"])
        #expect(outcome == .declined)
    }

    /// The account answered on this device, another of its devices (OWNTWO) rejected, and the caller selected OWNTWO's
    /// reject: this device ends at once as declined elsewhere, without waiting for its timeout or sending a hangup.
    @Test func answeringDeviceEndsWhenTheCallerSelectsAReject() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        await harness.remote("m.call.reject", CallContent.reject("c1", party: "OWNTWO"), from: SessionHarness.alice, in: room)
        let afterReject = await harness.phase(in: room)

        // Act
        await harness.remote("m.call.select_answer", CallContent.selectAnswer("c1", party: "BOBPARTY", selected: "OWNTWO"), in: room)
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(afterReject.isConnecting)
        #expect(outcome == .declinedElsewhere)
        #expect(harness.sender.types == ["m.call.answer"])
        #expect(harness.engine.live.isEmpty)
    }

    /// A selection naming a party that did not reject still ends the answering device as answered elsewhere.
    @Test func selectionOfAnotherAnswerEndsAsAnsweredElsewhere() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        await harness.remote("m.call.reject", CallContent.reject("c1", party: "OWNTWO"), from: SessionHarness.alice, in: room)

        // Act
        await harness.remote("m.call.select_answer", CallContent.selectAnswer("c1", party: "BOBPARTY", selected: "OWNTHREE"), in: room)

        // Assert
        #expect(await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1"))) == .answeredElsewhere)
    }

    /// An answer and then a reject while the invite is out: the answer is selected once and the reject is disregarded
    /// (spec: "if the calling device sees an answer before the reject, it disregards the reject event").
    @Test func answerBeforeRejectIsKeptAndRejectIgnored() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.remote("m.call.answer", CallContent.answer(call.call.rawValue, party: "BOBONE"), in: room)
        await harness.remote("m.call.reject", CallContent.reject(call.call.rawValue, party: "BOBTWO"), in: room)

        // Assert
        #expect(harness.sender.types == ["m.call.invite", "m.call.select_answer"])
        #expect(harness.sender.last("m.call.select_answer").signal.kind == .selectAnswer(TestIDs.party("BOBONE")))
        #expect(await harness.phase(in: room).isConnecting)
    }

    /// Bob leaving the room ends the call as his hangup in every open phase: nothing is sent and no media session is left.
    @Test(arguments: OpenPhase.allCases)
    func counterpartLeavingEndsTheCallAsAHangup(_ open: OpenPhase) async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await open.reach(harness, in: room)
        let sent = harness.sender.submissions.count

        // Act
        await harness.registry.memberLeft(SessionHarness.bob, in: room)
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .remoteHangup(.leftRoom))
        #expect(harness.sender.submissions.count == sent)
        #expect(harness.engine.live.isEmpty)
    }

    /// A third user leaving during a connected call leaves the call up.
    @Test func anotherMemberLeavingLeavesTheCallUp() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        // Act
        await harness.registry.memberLeft(TestIDs.user("@carol:fabric.test"), in: room)

        // Assert
        #expect(await harness.phase(in: room).isConnected)
        #expect(harness.engine.live == [ConnectedCalls.media])
    }
}

/// The phases a departure can end, and how a test reaches each.
enum OpenPhase: String, CaseIterable, Sendable {
    /// Bob's invite is presented.
    case incoming
    /// The account answered Bob's invite and its answer gathers its early candidates.
    case answering
    /// The account's invite is out.
    case inviting
    /// The answer was sent and ICE connects.
    case connecting
    /// Media flows.
    case connected
    /// The ICE restart is out.
    case renegotiating

    /// Brings `harness`'s call in `room` to this phase and returns its key.
    func reach(_ harness: SessionHarness, in room: RoomId) async throws -> CallKey {
        let incoming = CallKey(room: room, call: TestIDs.call("c1"))
        switch self {
        case .incoming:
            await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
            return incoming
        case .answering:
            await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
            await harness.registry.answer(in: room, capture: SessionHarness.capture)
            return incoming
        case .inviting:
            let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
            await harness.advance(.milliseconds(200))
            return call
        case .connecting:
            await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
            await harness.registry.answer(in: room, capture: SessionHarness.capture)
            await harness.advance(.milliseconds(200))
            return incoming
        case .connected:
            await ConnectedCalls.asCallee(harness, in: room)
            return incoming
        case .renegotiating:
            await ConnectedCalls.asCallee(harness, in: room)
            await harness.registry.networkChanged()
            return incoming
        }
    }
}
