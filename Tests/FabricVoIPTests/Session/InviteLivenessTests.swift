import FabricCore
import FabricProtocol
import FabricVoIP
import Testing

/// The in-app ring mirror presents an invite only under the system ring's rules (R149, PN 1.9, `InviteLiveness`): not
/// in a public room, not with less than 10 s left, an unknown age rings 60 s, and the wait for a key is subtracted.
@Suite struct InviteLivenessTests {
    /// The room of every test.
    private let room = TestIDs.room("liveness")

    /// An invite in a room whose join rule is public creates no session (spec "Invitees").
    @Test func publicRoomInviteIsNotPresented() async {
        // Arrange
        let harness = SessionHarness()

        // Act
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room, joinRule: .public)

        // Assert
        #expect(await harness.registry.sessions().isEmpty)
    }

    /// A 15 s invite 6 s old has 9 s left after the clamp, under the 10 s minimum: no session. The same invite 5 s old
    /// has exactly 10 s left and is presented.
    @Test func inviteWithLessThanTenSecondsLeftIsNotPresented() async {
        // Arrange
        let harness = SessionHarness()
        let other = TestIDs.room("other")

        // Act
        await harness.remote(
            "m.call.invite", CallContent.invite("short", party: "BOBPARTY", lifetime: 15_000), in: room,
            age: EventAge.atReceipt(reportedMilliseconds: 6_000, window: .unobserved))
        await harness.remote(
            "m.call.invite", CallContent.invite("enough", party: "BOBPARTY", lifetime: 15_000), in: other,
            age: EventAge.atReceipt(reportedMilliseconds: 5_000, window: .unobserved))

        // Assert
        #expect(await harness.registry.sessions().map(\.call.room) == [other])
    }

    /// A 90 s invite with no reported age rings 60 s, as the system ring does: still presented at 59.9 s, expired at
    /// 60 s.
    @Test func inviteWithUnknownAgeExpiresAfterSixtySeconds() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY", lifetime: 90_000), in: room)

        // Act
        await harness.advance(.milliseconds(59_900))
        let before = await harness.phase(in: room)
        await harness.advance(.milliseconds(100))
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(before.isIncoming)
        #expect(outcome == .inviteExpired)
    }

    /// An invite without an age that waited 55 s for its key has 5 s of its 60 s left, under the minimum: no session.
    /// One that waited 45 s is presented and expires 15 s later.
    @Test func inviteWaitingForItsKeyLosesTheWaitedTime() async {
        // Arrange
        let harness = SessionHarness()
        let other = TestIDs.room("other")
        await harness.remote("m.call.invite", CallContent.invite("late", party: "BOBPARTY", lifetime: 90_000), in: room, sinceReceipt: .seconds(55))
        await harness.remote("m.call.invite", CallContent.invite("waited", party: "BOBPARTY", lifetime: 90_000), in: other, sinceReceipt: .seconds(45))

        // Act
        let presented = await harness.registry.sessions().map(\.call.room)
        await harness.advance(.milliseconds(14_900))
        let before = await harness.phase(in: other)
        await harness.advance(.milliseconds(100))
        let outcome = await harness.registry.outcome(of: CallKey(room: other, call: TestIDs.call("waited")))

        // Assert
        #expect(presented == [other])
        #expect(before.isIncoming)
        #expect(outcome == .inviteExpired)
    }

    /// A call-waiting invite during a call follows the same rules: in a public room it is not presented beside the call.
    @Test func callWaitingInAPublicRoomIsNotPresented() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        // Act
        await harness.remote(
            "m.call.invite", CallContent.invite("waiting", party: "CAROLPTY"), from: TestIDs.user("@carol:fabric.test"), in: TestIDs.room("public"),
            joinRule: .public)

        // Assert
        #expect(await harness.registry.sessions().map(\.call.room) == [room])
    }

    /// The shared rule's table: lifetime capped at 120 s, age clamped to 10 s, 60 s for an unknown age, time since
    /// receipt subtracted.
    @Test(arguments: [
        LivenessCase(lifetime: .seconds(90), age: 2_000, since: .zero, remaining: .seconds(88)),
        LivenessCase(lifetime: .seconds(300), age: 0, since: .zero, remaining: .seconds(120)),
        LivenessCase(lifetime: .seconds(90), age: 600_000, since: .zero, remaining: .seconds(80)),
        LivenessCase(lifetime: .seconds(90), age: nil, since: .zero, remaining: .seconds(60)),
        LivenessCase(lifetime: .seconds(30), age: nil, since: .seconds(5), remaining: .seconds(25)),
        LivenessCase(lifetime: .seconds(90), age: 3_000, since: .seconds(7), remaining: .seconds(80)),
    ])
    func remainingFollowsTheRingRule(_ example: LivenessCase) {
        // Arrange
        let age = EventAge.atReceipt(reportedMilliseconds: example.age, window: .unobserved)

        // Act
        let remaining = InviteLiveness.remaining(lifetime: example.lifetime, age: age, sinceReceipt: example.since)

        // Assert
        #expect(remaining == example.remaining)
    }
}

/// One row of the ring rule's table.
struct LivenessCase: Sendable, CustomTestStringConvertible {
    /// The invite's lifetime.
    let lifetime: Duration
    /// The reported age in milliseconds, none when unreported.
    let age: Int64?
    /// The time since receipt.
    let since: Duration
    /// The ring time left.
    let remaining: Duration

    /// The row's inputs.
    var testDescription: String { "lifetime \(lifetime) age \(age.map(String.init) ?? "unknown") since \(since)" }
}

extension Optional where Wrapped == CallSessionPhase {
    /// Whether the phase is a presented invite.
    var isIncoming: Bool {
        guard case .incoming = self else {
            return false
        }
        return true
    }
}
