import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// The rules of `m.call.negotiate` (spec `m.call.negotiate`, `voip_events.md` "Politeness"; R148, A100): a received
/// offer is answered with a negotiate answer, the polite callee yields in a collision and the caller ignores, an
/// expired negotiation is ignored, and a version 0 peer (only the number 0) is never sent one.
@Suite struct NegotiateRulesTests {
    /// The room of every test.
    private let room = TestIDs.room("negotiate")

    /// A remote negotiate offer during a connected call is applied by the engine and answered with an
    /// `m.call.negotiate` whose description is an answer.
    @Test func remoteNegotiateOfferWhileConnectedIsAnsweredWithNegotiate() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let before = harness.engine.operations.count

        // Act
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)

        // Assert
        #expect(harness.engine.operations.dropFirst(before).contains(.answer(ConnectedCalls.media)))
        #expect(harness.sender.types.last == "m.call.negotiate")
        #expect(NegotiationContent.descriptionType(of: harness.sender.last("m.call.negotiate")) == .answer)
        #expect(await harness.phase(in: room).isConnected)
    }

    /// The callee's own ICE restart is out when Bob's offer arrives: the callee is polite, so the engine answers Bob's
    /// offer, a negotiate answer is sent, and the call is connected again once ICE connects.
    @Test func calleeInACollisionRollsBackAndAnswers() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.networkChanged()
        let restarting = await harness.phase(in: room)
        let before = harness.engine.operations.count

        // Act
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)
        await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)

        // Assert
        #expect(restarting.negotiationProgress == .awaitingAnswer)
        #expect(Array(harness.engine.operations.dropFirst(before)) == [.answer(ConnectedCalls.media)])
        #expect(NegotiationContent.descriptionType(of: harness.sender.last("m.call.negotiate")) == .answer)
        #expect(await harness.phase(in: room).isConnected)
    }

    /// The caller's own ICE restart is out when Bob's offer arrives: the caller is impolite, so nothing is answered or
    /// sent and its restart still waits for Bob's answer.
    @Test func callerInACollisionIgnoresTheRemoteOffer() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await ConnectedCalls.asCaller(harness, in: room)
        await harness.registry.networkChanged()
        let operations = harness.engine.operations.count
        let sent = harness.sender.types

        // Act
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate(call.call.rawValue, party: "BOBONE", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)

        // Assert
        #expect(harness.engine.operations.count == operations)
        #expect(harness.sender.types == sent)
        #expect(await harness.phase(in: room).negotiationProgress == .awaitingAnswer)
    }

    /// A negotiate offer whose age (11 s) reached its 10 s lifetime is ignored: no engine operation, nothing sent, the
    /// phase unchanged.
    @Test func expiredNegotiateIsIgnored() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let operations = harness.engine.operations.count
        let sent = harness.sender.types

        // Act
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendonly"), lifetime: 10_000),
            in: room, age: EventAge.atReceipt(reportedMilliseconds: 11_000, window: .unobserved))

        // Assert
        #expect(harness.engine.operations.count == operations)
        #expect(harness.sender.types == sent)
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == HoldState.none)
    }

    /// The same offer 5 s old, and one 5 s old that waited 6 s for its key, are judged by age plus wait: the first is
    /// answered, the second (11 s in all) ignored.
    @Test func negotiateAgeCountsTheWaitForItsKey() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let offer = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv"), lifetime: 10_000)
        let fiveSeconds = EventAge.atReceipt(reportedMilliseconds: 5_000, window: .unobserved)
        let before = harness.sender.types.filter { $0 == "m.call.negotiate" }.count

        // Act
        await harness.remote("m.call.negotiate", offer, in: room, age: fiveSeconds, sinceReceipt: .seconds(6))
        let afterLate = harness.sender.types.filter { $0 == "m.call.negotiate" }.count
        await harness.remote("m.call.negotiate", offer, in: room, age: fiveSeconds)
        let afterFresh = harness.sender.types.filter { $0 == "m.call.negotiate" }.count

        // Assert
        #expect(afterLate == before)
        #expect(afterFresh == before + 1)
    }

    /// A version 0 caller answered and connected is never sent `m.call.negotiate`: a network change and a 5 s
    /// interruption restart nothing, the call still waits 15 s in, and the interruption ends it 30 s after the loss with
    /// one `ice_timeout` hangup.
    @Test func versionZeroCalleeIsNeverSentNegotiate() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room, version: 0, metadata: nil)

        // Act
        await harness.registry.networkChanged()
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(5))
        let interrupted = await harness.phase(in: room)
        await harness.advance(.seconds(10))
        let waiting = await harness.phase(in: room)
        await harness.advance(.seconds(15))
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(interrupted.isConnected)
        #expect(waiting.isConnected)
        #expect(!harness.sender.types.contains("m.call.negotiate"))
        #expect(!harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .restart)))
        #expect(outcome == .iceTimeout)
        #expect(harness.sender.types.filter { $0 == "m.call.hangup" }.count == 1)
    }

    /// Bob answers the account's invite with version 0: the call never renegotiates either, and a negotiate offer Bob
    /// sends anyway is not answered.
    @Test func versionZeroAnswerToOurInviteDisablesRenegotiation() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await ConnectedCalls.asCaller(harness, in: room, version: 0, metadata: nil)

        // Act
        await harness.registry.networkChanged()
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate(call.call.rawValue, party: "BOBONE", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(30))
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(!harness.sender.types.contains("m.call.negotiate"))
        #expect(!harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .restart)))
        #expect(!harness.engine.operations.contains(.answer(ConnectedCalls.media)))
        #expect(outcome == .iceTimeout)
    }

    /// Only the number 0 is version 0 (spec `voip_events.md` lines 15-17): every other value, the string `"0"`
    /// included, reads as version 1.
    @Test(arguments: [
        VersionCase(version: 0, level: .legacy), VersionCase(version: "0", level: .current), VersionCase(version: "1", level: .current),
        VersionCase(version: 1, level: .current), VersionCase(version: "2", level: .current), VersionCase(version: "1.1", level: .current),
    ])
    func onlyTheNumberZeroIsVersionZero(_ example: VersionCase) {
        // Arrange
        let content = CallContent.hangup("c1", party: "BOBPARTY", version: example.version)

        // Act
        let signal = Signals.decode("m.call.hangup", content, from: SessionHarness.bob)

        // Assert
        #expect(signal.level == example.level)
    }

    /// Hold, Turn On Camera and sharing are offered in a connected voice call for every version but the number 0, the
    /// string `"0"` included.
    @Test(arguments: ["0", "1", "2", "1.1"] as [JSONValue])
    func negotiatedControlsOfferedForEveryVersionButZero(_ version: JSONValue) async {
        // Arrange
        let harness = SessionHarness()

        // Act
        await ConnectedCalls.asCallee(harness, in: room, version: version)
        let controls = await harness.phase(in: room)?.controls

        // Assert
        #expect(controls == NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled))
    }

    /// No negotiated control is offered when the invite (Bob calls) or the selected answer (Bob answers) is version 0,
    /// and asking for a hold anyway is unavailable and sends nothing.
    @Test func negotiatedControlsAbsentWhenEitherSideIsVersionZero() async throws {
        // Arrange
        let calleeHarness = SessionHarness()
        let callerHarness = SessionHarness()
        await ConnectedCalls.asCallee(calleeHarness, in: room, version: 0, metadata: nil)
        _ = try await ConnectedCalls.asCaller(callerHarness, in: room, version: 0, metadata: nil)

        // Act
        let asCallee = await calleeHarness.phase(in: room)?.controls
        let asCaller = await callerHarness.phase(in: room)?.controls
        let hold = await ConnectedCalls.attempt(.hold, calleeHarness, in: room)

        // Assert
        #expect(asCallee == NegotiatedControls.none)
        #expect(asCaller == NegotiatedControls.none)
        #expect(hold.outcome == .unavailable)
        #expect(hold.sent.isEmpty)
        #expect(hold.operations.isEmpty)
    }

    /// While the account's invite rings, before an answer is selected, the call's facts are unknown and no negotiated
    /// control is offered.
    @Test func negotiatedControlsAbsentBeforeAnAnswerIsSelected() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)

        // Act
        await harness.advance(.milliseconds(200))
        let controls = await harness.phase(in: room)?.controls

        // Assert
        #expect(controls == NegotiatedControls.none)
    }
}

/// One `version` value and the level it reads as.
struct VersionCase: Sendable, CustomTestStringConvertible {
    /// The wire value.
    let version: JSONValue
    /// The level.
    let level: CallProtocolLevel

    /// The wire value as the test's name.
    var testDescription: String { String(decoding: version.encoded(), as: UTF8.self) }
}

extension Optional where Wrapped == CallSessionPhase {
    /// The progress of a renegotiation, nothing in any other phase.
    var negotiationProgress: NegotiationProgress? {
        guard case .renegotiating(_, let negotiation) = self else {
            return nil
        }
        return negotiation.progress
    }
}
