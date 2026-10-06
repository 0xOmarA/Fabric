import FabricCore
import FabricNotify
import FabricVoIP
import Testing

/// PN-T10 and the pure half of PN-T15: the ring decider's table (PN 1.9).
struct RingDeciderTests {
    /// Inputs of a live, ringable invite of 60 s lifetime received just now, with an age of 2 s.
    static func ringable(
        direction: CallDirection = .incoming, invitee: InviteeScope = .anyMember, joinRule: RingJoinRule = .notPublic, push: RingPush = .notifies,
        settlement: CallSettlement = .open, arrival: ArrivalClass = .live, ageMilliseconds: Int64? = 2_000, lifetime: Duration = .seconds(60),
        sinceReceipt: Duration = .zero, busy: RingBusy = .idle
    ) -> RingInputs {
        RingInputs(
            direction: direction, invitee: invitee, joinRule: joinRule, push: push, settlement: settlement, arrival: arrival,
            age: EventAge.atReceipt(reportedMilliseconds: ageMilliseconds, window: .unobserved), lifetime: lifetime, sinceReceipt: sinceReceipt, busy: busy)
    }

    /// Each row of PN 1.9: an own call, an invite for another user, a public room, silent rules, a settled call, an
    /// expired invite, unknown age live and catch-up, a catch-up invite, and a busy account each give the stated
    /// decision; a ringable invite rings for its remaining lifetime.
    @Test func ringDeciderTable() {
        // Arrange
        let rows: [(RingInputs, RingDecision)] = [
            (Self.ringable(), .ring(remaining: .seconds(58))),
            (Self.ringable(direction: .outgoing), .noRing(.ownCall)),
            (Self.ringable(invitee: .anotherUser), .noRing(.notForMe)),
            (Self.ringable(invitee: .ownUser), .ring(remaining: .seconds(58))),
            (Self.ringable(joinRule: .public), .noRing(.publicRoom)),
            (Self.ringable(push: .silent), .noRing(.silentByRules)),
            (Self.ringable(settlement: .settled), .noRing(.alreadySettled)),
            (Self.ringable(sinceReceipt: .seconds(51)), .noRing(.expired)),
            (Self.ringable(ageMilliseconds: nil), .ring(remaining: .seconds(60))),
            (Self.ringable(arrival: .catchUp, ageMilliseconds: nil), .noRing(.unknownAgeOutsideLive)),
            (Self.ringable(arrival: .catchUp), .noRing(.catchUpArrival)),
            (Self.ringable(busy: .inAnotherCall), .waiting(remaining: .seconds(58))),
            (Self.ringable(lifetime: .seconds(600)), .ring(remaining: .seconds(118))),
        ]

        // Act
        let decisions = rows.map { RingDecider.decide($0.0) }

        // Assert
        #expect(decisions == rows.map(\.1))
    }

    /// A ring's end leaves a missed call only when nobody took the call: the caller ended it or it expired.
    @Test func onlyUnansweredEndsLeaveAMissedCall() {
        // Arrange
        let outcomes = RingOutcome.allCases

        // Act
        let missed = outcomes.filter(\.leavesMissedCall)

        // Assert
        #expect(missed == [.callerEnded, .expired])
    }

    /// PN-T15's decider rows: a live invite of 60 s lifetime rings 50 s with an implausible age of 70 s (the age
    /// counts at most 10 s), 60 s with a negative age (clamped to zero), 60 s with an unknown age; a catch-up invite
    /// never rings.
    @Test func ringDurationIgnoresImplausibleAgeInTheDecider() {
        // Arrange
        let implausible = Self.ringable(ageMilliseconds: 70_000)
        let negative = Self.ringable(ageMilliseconds: -300_000)
        let unknown = Self.ringable(ageMilliseconds: nil)
        let catchUp = Self.ringable(arrival: .catchUp, ageMilliseconds: 70_000)

        // Act
        let decisions = [implausible, negative, unknown, catchUp].map(RingDecider.decide)

        // Assert
        #expect(decisions == [.ring(remaining: .seconds(50)), .ring(remaining: .seconds(60)), .ring(remaining: .seconds(60)), .noRing(.catchUpArrival)])
    }

    /// A catch-up invite inside its lifetime is shown as "Call from"; an older one, or one without an age, as a
    /// missed call.
    @Test func catchUpInviteInsideItsLifetimeIsACallFrom() {
        // Arrange
        let lifetime = Duration.seconds(60)

        // Act
        let inside = RingDecider.catchUpStillWithinLifetime(
            lifetime: lifetime, age: EventAge.atReceipt(reportedMilliseconds: 20_000, window: .unobserved), sinceReceipt: .seconds(5))
        let after = RingDecider.catchUpStillWithinLifetime(
            lifetime: lifetime, age: EventAge.atReceipt(reportedMilliseconds: 50_000, window: .unobserved), sinceReceipt: .seconds(15))
        let unknown = RingDecider.catchUpStillWithinLifetime(lifetime: lifetime, age: .unknown(.notReportedByServer), sinceReceipt: .zero)

        // Assert
        #expect(inside)
        #expect(!after)
        #expect(!unknown)
    }
}
