import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The owner's deadline timer for verification flows (EI 1.24, R2-NOTIFICATIONS-13): with no verification traffic at
/// all, a flow ends at its `expiresAt` on the homeserver clock; a flow written while the timer waits re-arms it; a new
/// owner commits a deadline that passed before it took over as soon as its first response is known; a timeout's
/// commit begins at the injected clock's instant; and a self-verification still waiting for secrets ends
/// `verifiedWithoutSecrets` (C68). Time is one manual source under both the homeserver clock and the timer, the timer is
/// a tracked task, and each test reads where it parked (`DeadlinePark`) after settling, so every path runs on every
/// run. Weaker oracle: Fabric's own store; no counterpart takes part in a timeout.
@Suite(.scratchDirectory, .scenarioAudit)
struct VerificationDeadlinesTests {
    /// The homeserver's time when each scenario starts.
    private static let start = ServerInstant(milliseconds: 1_800_000_000_000)

    /// Two requests wait for the user, due 10 and 20 minutes from now. The timer parks until the first deadline; a
    /// millisecond short of it nothing ends, at it the first request times out while the second still waits and the
    /// timer parks until the second; 10 more minutes end the second, and the timer then waits for a flow change with no
    /// sleeper left on the clock.
    @Test func requestsTimeOutAtTheirDeadlinesOnTheManualClock() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        unit.clock.observe(Self.start)
        try await unit.storeRequest("first", expiresAt: Self.start.advanced(by: .seconds(600)))
        try await unit.storeRequest("second", expiresAt: Self.start.advanced(by: .seconds(1_200)))

        // Act
        let steps = try await unit.withDeadlines {
            let firstPark = unit.parks.all
            await unit.time.advance(by: .milliseconds(599_999))
            let early = try await unit.phase("first")
            await unit.time.advance(by: .milliseconds(1))
            let first = try await unit.phase("first")
            let second = try await unit.phase("second")
            await unit.time.advance(by: .seconds(600))
            return DeadlineSteps(firstPark: firstPark, early: early, first: first, second: second, sleepers: unit.time.sleeperCount)
        }

        // Assert
        #expect(steps.firstPark == [.until(Self.start.advanced(by: .seconds(600)))])
        #expect(steps.early.map(Self.isRequested) == true)
        #expect(steps.first == .done(.timedOut))
        #expect(steps.second.map(Self.isRequested) == true)
        #expect(try await unit.phase("second") == .done(.timedOut))
        #expect(
            Self.distinct(unit.parks.all) == [
                .until(Self.start.advanced(by: .seconds(600))), .until(Self.start.advanced(by: .seconds(1_200))), .noDeadline,
            ])
        #expect(steps.sleepers == 0)
    }

    /// The timer is already parked with no flow at all when a request due in 5 minutes is stored: the request's write
    /// wakes it for exactly one pass, which re-arms it until that deadline, and the request ends there.
    @Test func flowStoredWhileTheTimerIsParkedRearmsIt() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        unit.clock.observe(Self.start)

        // Act
        let parks = try await unit.withDeadlines {
            let beforeTheRequest = unit.parks.all
            try await unit.storeRequest("late", expiresAt: Self.start.advanced(by: .seconds(300)))
            await unit.time.settle()
            let afterTheRequest = unit.parks.all
            await unit.time.advance(by: .seconds(300))
            return [beforeTheRequest, afterTheRequest]
        }

        // Assert
        #expect(parks == [[.noDeadline], [.noDeadline, .until(Self.start.advanced(by: .seconds(300)))]])
        #expect(try await unit.phase("late") == .done(.timedOut))
        #expect(Self.distinct(unit.parks.all) == [.noDeadline, .until(Self.start.advanced(by: .seconds(300))), .noDeadline])
    }

    /// The timer starts before any response carried the homeserver's time, as an owner does after a handover, with a
    /// request whose deadline already passed: it parks waiting for the time and ends nothing. Once a response's `Date`
    /// is observed and the first segment commits, the request ends timed out at once, without the clock moving.
    @Test func newOwnerParkedOnUnknownTimeCommitsAPassedDeadlineOnItsFirstResponse() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        let firstResponse = Self.start
        try await unit.storeRequest("expired", expiresAt: firstResponse.advanced(by: .seconds(-30)))

        // Act
        let beforeTheResponse = try await unit.withDeadlines {
            let parked = unit.parks.all
            let phase = try await unit.phase("expired")
            unit.clock.observe(firstResponse)
            try await unit.commitSomething()
            await unit.time.settle()
            return ParkedPhase(parks: parked, phase: phase)
        }

        // Assert
        #expect(beforeTheResponse.parks == [.homeserverTimeUnknown])
        #expect(beforeTheResponse.phase.map(Self.isRequested) == true)
        #expect(try await unit.phase("expired") == .done(.timedOut))
        #expect(Self.distinct(unit.parks.all) == [.homeserverTimeUnknown, .noDeadline])
        #expect(unit.time.continuous.now.offset == .zero)
    }

    /// A request due an hour from now times out when the process clock moves the hour, in a timer commit that begins
    /// at the moved instant (backbone 3.7, CR-W6-4), never at the system clock behind the injected one.
    @Test func timeoutCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = TrustCommitProbe()
        let unit = try await DeadlineUnit.make(projections: [probe])
        unit.clock.observe(Self.start)
        try await unit.storeRequest("hour", expiresAt: Self.start.advanced(by: .seconds(3_600)))
        let begin = unit.time.continuous.continuousInstant

        // Act
        try await unit.withDeadlines {
            await unit.time.advance(by: .seconds(3_600))
        }

        // Assert
        #expect(try await unit.phase("hour") == .done(.timedOut))
        #expect(probe.beginnings(of: VerificationDeadlines.job).map { begin.duration(to: $0) } == [.seconds(3_600)])
    }

    /// Self-verification of this device got the self-signing key, signed itself and read the signature back, but
    /// the master and user-signing keys never come: at the deadline the flow ends `verifiedWithoutSecrets` naming
    /// exactly those two, so the user is offered to retry the transfer (C68).
    @Test func selfVerificationMissingSecretsEndsWithoutSecretsAtItsDeadline() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        unit.clock.observe(Self.start)
        try await unit.storeAwaitingSecrets(
            "self", verifier: try DeviceId("OTHERDEV"), requested: [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning],
            received: [.crossSigningSelfSigning], selfSignature: .confirmed, expiresAt: Self.start.advanced(by: .seconds(600)))

        // Act
        let early = try await unit.withDeadlines {
            await unit.time.advance(by: .milliseconds(599_999))
            let early = try await unit.phase("self")
            await unit.time.advance(by: .milliseconds(1))
            return early
        }

        // Assert
        guard case .awaitingSecrets = early else {
            Issue.record("the self-verification ended before its deadline: \(String(describing: early))")
            return
        }
        #expect(try await unit.phase("self") == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .crossSigningUserSigning])))
    }

    /// `parks` without repeats of the same park in a row: the timer's own timeout commit wakes it for one more pass
    /// that parks where the last one did.
    private static func distinct(_ parks: [DeadlinePark]) -> [DeadlinePark] {
        parks.reduce(into: []) { kept, park in
            if kept.last != park {
                kept.append(park)
            }
        }
    }

    /// Whether `phase` waits for the user.
    private static func isRequested(_ phase: VerificationPhase) -> Bool {
        if case .requested = phase { true } else { false }
    }
}

/// What the two-request scenario read between its steps.
private struct DeadlineSteps: Sendable {
    /// The timer's parks before the clock moved.
    let firstPark: [DeadlinePark]
    /// The first request a millisecond before its deadline.
    let early: VerificationPhase?
    /// The first request at its deadline.
    let first: VerificationPhase?
    /// The second request at the first deadline.
    let second: VerificationPhase?
    /// The sleepers left once both requests ended.
    let sleepers: Int
}

/// The timer's parks and a flow's phase, read together.
private struct ParkedPhase: Sendable {
    /// The parks so far.
    let parks: [DeadlinePark]
    /// The phase.
    let phase: VerificationPhase?
}
