import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Each answer belongs to one negotiation and is applied to no other (spec `m.call.negotiate`, "Politeness"; WebRTC
/// perfect negotiation): the engine's answer to the peer's offer is sent as that answer even when this device began a
/// negotiation of its own while the engine was making it, and the peer's answer to an earlier offer of this device's,
/// given up since, does not complete a newer one. Both sides of a crossing are forced with the fake engine holding the
/// answer in flight.
@Suite struct AnswerBelongsToItsNegotiationTests {
    /// The room of every test.
    private let room = TestIDs.room("answers")

    /// Bob's negotiate offer in call `call`, as `party`.
    private static func offer(_ call: String = "c1", party: String = "BOBPARTY", audio: String = "sendrecv") -> JSONValue {
        NegotiationContent.negotiate(call, party: party, type: "offer", sdp: NegotiationContent.sdp(audio: audio))
    }

    /// Bob's negotiate answer in call `call`, as `party`.
    private static func answer(_ call: String = "c1", party: String = "BOBPARTY", audio: String = "recvonly") -> JSONValue {
        NegotiationContent.negotiate(call, party: party, type: "answer", sdp: NegotiationContent.sdp(audio: audio))
    }

    /// The description types of the negotiate events sent, in order.
    private static func negotiations(_ harness: SessionHarness) -> [String] {
        harness.sender.submissions.filter { $0.signal.eventType == "m.call.negotiate" }.map {
            switch $0.signal.kind {
            case .negotiate(let description, _, _): description.descriptionType == .offer ? "offer" : "answer"
            default: "other"
            }
        }
    }

    /// Waits on the registry's published changes, subscribed before the change was asked for, for the first snapshot
    /// of `room` whose phase satisfies `matches`; false when the stream ends first.
    private static func first(
        of updates: TrackedStream<CallSessionSnapshot>, in room: RoomId, _ matches: (CallSessionPhase?) -> Bool
    ) async -> Bool {
        for await snapshot in updates where snapshot.call.room == room && matches(snapshot.phase) {
            return true
        }
        return false
    }

    /// The callee (polite) answers Bob's offer; while the engine makes that answer the user chooses Hold Call. The answer
    /// goes out as the answer to Bob's offer and the hold's own offer follows it, still waiting for Bob's answer: the
    /// answer did not complete the hold, and the hold's offer was neither applied unsent nor rolled back.
    @Test func calleesAnswerToThePeerIsNotTakenAsItsOwnHold() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        harness.engine.holdNext(.answer)
        let room = room
        let delivering = Task { await harness.remote("m.call.negotiate", Self.offer(), in: room) }
        await harness.engine.parked()
        let before = harness.engine.operations.count

        // Act
        let updates = await harness.registry.updates()
        let holding = Task { await harness.registry.requestChange(.hold, in: room) }
        let holdStarted = await Self.first(of: updates, in: room) { $0.purpose == .hold }
        harness.engine.releaseParked()
        await delivering.value
        _ = await holding.value
        let phase = await harness.phase(in: room)

        // Assert
        let media = ConnectedCalls.media
        #expect(holdStarted)
        #expect(Self.negotiations(harness) == ["answer", "offer"])
        #expect(Array(harness.engine.operations.dropFirst(before)).filter { $0 != .setHold(media, .hold) } == [.answer(media), .makeOffer(media, .none)])
        #expect(phase.purpose == .hold && phase.negotiationProgress == .awaitingAnswer)
    }

    /// The caller (impolite) answers Bob's offer; while the engine makes that answer the network changes and the caller
    /// restarts ICE. The answer goes out as Bob's answer and the restart's offer follows it, waiting for Bob's answer.
    @Test func callersAnswerToThePeerIsNotTakenAsItsOwnRestart() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await ConnectedCalls.asCaller(harness, in: room)
        harness.engine.holdNext(.answer)
        let room = room
        let offer = Self.offer(call.call.rawValue, party: "BOBONE")
        let delivering = Task { await harness.remote("m.call.negotiate", offer, in: room) }
        await harness.engine.parked()

        // Act
        let updates = await harness.registry.updates()
        let changing = Task { await harness.registry.networkChanged() }
        let restartStarted = await Self.first(of: updates, in: room) { $0.purpose == .iceRestart }
        harness.engine.releaseParked()
        await delivering.value
        await changing.value
        let phase = await harness.phase(in: room)

        // Assert
        #expect(restartStarted)
        #expect(Self.negotiations(harness) == ["answer", "offer"])
        #expect(phase.purpose == .iceRestart && phase.negotiationProgress == .awaitingAnswer)
        #expect(!harness.engine.operations.contains(.rollback(ConnectedCalls.media)))
    }

    /// A hold whose answer never came is undone after its 90 s lifetime; a second hold starts 5 s later. Bob's answer to
    /// the first hold then arrives 2 s into the second, which the server says he sent 60 s ago, before the second hold
    /// began: it is not applied. His answer to the second hold, sent a second ago, completes it.
    @Test func answerToAnEarlierOfferGivenUpSinceIsNotApplied() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        _ = await harness.registry.requestChange(.hold, in: room)
        await harness.advance(.seconds(90))
        await harness.advance(.seconds(5))
        let second = await harness.registry.requestChange(.hold, in: room)
        await harness.advance(.seconds(2))
        let accepted = { harness.engine.operations.filter { $0 == .accept(ConnectedCalls.media) }.count }

        // Act
        await harness.remote(
            "m.call.negotiate", Self.answer(), in: room, age: EventAge.atReceipt(reportedMilliseconds: 60_000, window: .unobserved))
        let afterStale = (phase: await harness.phase(in: room), accepted: accepted())
        await harness.remote(
            "m.call.negotiate", Self.answer(), in: room, age: EventAge.atReceipt(reportedMilliseconds: 1_000, window: .unobserved))
        let outcome = await second.settledOutcome()

        // Assert
        #expect(afterStale.accepted == 0)
        #expect(afterStale.phase.purpose == .hold && afterStale.phase.negotiationProgress == .awaitingAnswer)
        #expect(accepted() == 1)
        #expect(outcome == .changed)
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == .local)
    }

    /// The two servers' clocks are 20 s apart, so the server reports Bob's answer to a hold as 20 s old though he sent
    /// it a second after the hold began. This call gave up no offer, so the answer completes the hold, whatever its age
    /// reads.
    @Test func answerReportedOlderBySkewedClocksCompletesTheHold() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let hold = await harness.registry.requestChange(.hold, in: room)
        await harness.advance(.seconds(2))

        // Act
        await harness.remote(
            "m.call.negotiate", Self.answer(), in: room, age: EventAge.atReceipt(reportedMilliseconds: 20_000, window: .unobserved))
        await harness.advance(.seconds(90))
        let outcome = await hold.settledOutcome()

        // Assert
        #expect(outcome == .changed)
    }

    /// A hold was given up after 90 s; a second hold began 5 s later. An answer the server reports as 20 s old, which
    /// skewed clocks can make of one sent just now, is within the 30 s margin and completes the second hold.
    @Test func answerWithinTheMarginCompletesTheHoldAfterAnOfferWasGivenUp() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        _ = await harness.registry.requestChange(.hold, in: room)
        await harness.advance(.seconds(90))
        await harness.advance(.seconds(5))
        let second = await harness.registry.requestChange(.hold, in: room)
        await harness.advance(.seconds(2))

        // Act
        await harness.remote(
            "m.call.negotiate", Self.answer(), in: room, age: EventAge.atReceipt(reportedMilliseconds: 20_000, window: .unobserved))
        await harness.advance(.seconds(90))
        let outcome = await second.settledOutcome()

        // Assert
        #expect(outcome == .changed)
    }
}

extension Optional where Wrapped == CallSessionPhase {
    /// What the phase renegotiates, if it renegotiates.
    fileprivate var purpose: NegotiationPurpose? {
        guard case .renegotiating(_, let negotiation) = self else {
            return nil
        }
        return negotiation.purpose
    }
}
