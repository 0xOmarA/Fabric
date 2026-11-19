import FabricCore
import FabricProtocol
import FabricVoIP
import Testing

/// The 10 s signalling deadline of ES 1.6.4 counts from a send's first transmit attempt (attack R1-IC-12).
@Suite struct SignallingDeadlineTests {
    /// The room every test uses.
    private let room = TestIDs.room("deadline")

    /// An invite that waits 30 s before its first transmit attempt (key shares, the identity gate) is not
    /// late; it fails 10 s after that first attempt, a later attempt does not move the deadline, and the call's
    /// pending signalling is cancelled and its media released.
    @Test func signallingDeadlineStartsAtFirstTransmit() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        let invite = harness.sender.last("m.call.invite")

        // Act
        await harness.advance(.seconds(30))
        let afterWaiting = await harness.phase(in: room)
        await invite.reporter.report(.transmitAttempted)
        await harness.advance(.seconds(5))
        await invite.reporter.report(.transmitAttempted)
        await harness.advance(.milliseconds(4_900))
        let justBefore = await harness.phase(in: room)
        await harness.advance(.milliseconds(100))
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(afterWaiting.isInviting)
        #expect(justBefore.isInviting)
        #expect(outcome == .signallingFailed)
        #expect(harness.sender.cancelled == [call])
        #expect(harness.engine.live.isEmpty)
        #expect(await harness.registry.activity() == .quiescent)
    }

    /// A delivered invite is no longer tracked: the call keeps inviting until its lifetime ends and then hangs
    /// up with `invite_timeout`, after cancelling whatever of the call was still waiting to be sent.
    @Test func deliveredInviteTimesOutAfterItsLifetime() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        let invite = harness.sender.last("m.call.invite")
        await invite.reporter.report(.transmitAttempted)
        await invite.reporter.report(.delivered(TestIDs.event("invite")))

        // Act
        await harness.advance(.seconds(89))
        let before = await harness.phase(in: room)
        await harness.advance(.seconds(1))
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(before.isInviting)
        #expect(outcome == .inviteTimeout)
        #expect(harness.sender.last("m.call.hangup").signal.kind == .hangup(.inviteTimeout))
        #expect(harness.sender.log.suffix(2) == ["cancel", "m.call.hangup"])
    }

    /// An invite whose send was attempted and never confirmed (the server may have delivered it and its answer was lost)
    /// fails its signalling 10 s later: the call's pending sends are cancelled first and then one `m.call.hangup` is
    /// submitted that nothing tracks, so the peer stops ringing once it is delivered. Before, the call ended here with
    /// "could not reach the server" and the peer rang out its 90 s for nobody.
    @Test
    func aSignallingFailureAfterTheInviteWasSentCancelsAndThenHangsUp() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        let invite = harness.sender.last("m.call.invite")
        await invite.reporter.report(.transmitAttempted)
        let submittedBefore = harness.sender.submissions.count

        // Act
        await harness.advance(.seconds(10))
        let outcome = await harness.registry.outcome(of: call)
        let after = Array(harness.sender.submissions.dropFirst(submittedBefore))

        // Assert
        #expect(outcome == .signallingFailed)
        #expect(harness.sender.cancelled == [call])
        #expect(harness.sender.cancelledAfter == [submittedBefore])
        #expect(after.map(\.signal.eventType) == ["m.call.hangup"])
        #expect(after.map(\.signal.call) == [call])
        #expect(await harness.registry.activity() == .quiescent)
    }

    /// An invite never transmitted is still unsent when its lifetime ends: the call fails its signalling.
    @Test func inviteStillUnsentWhenItsLifetimeEndsFailsSignalling() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.advance(.milliseconds(89_900))
        let before = await harness.phase(in: room)
        await harness.advance(.milliseconds(100))
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(before.isInviting)
        #expect(outcome == .signallingFailed)
        #expect(harness.sender.cancelled == [call])
    }
}

extension Optional where Wrapped == CallSessionPhase {
    /// Whether the phase is `inviting`.
    var isInviting: Bool {
        guard case .inviting = self else { return false }
        return true
    }

    /// Whether the phase is `connecting`.
    var isConnecting: Bool {
        guard case .connecting = self else { return false }
        return true
    }

    /// Whether the phase is `connected`.
    var isConnected: Bool {
        guard case .connected = self else { return false }
        return true
    }
}
