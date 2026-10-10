import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import Foundation
import Testing

/// The owner's deadline timer for verification flows (EI 1.24, R2-NOTIFICATIONS-13): with no verification
/// traffic at all, a flow ends at its `expiresAt` on the homeserver clock, a new owner commits a deadline that
/// passed before it took over as soon as its first response is known, and a self-verification still waiting for
/// secrets ends `verifiedWithoutSecrets` (C68). Time is a test clock under both the homeserver clock and the
/// timer. Weaker oracle: Fabric's own store; no counterpart takes part in a timeout.
@Suite(.scratchDirectory, .scenarioAudit)
struct VerificationDeadlinesTests {
    /// Two requests wait for the user, due 10 and 20 minutes from now. Moving the clock 10 minutes ends the
    /// first timed out while the second still waits; 10 more minutes end the second.
    @Test func requestsTimeOutAtTheirDeadlinesWithoutVerificationTraffic() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        let start = ServerInstant(milliseconds: 1_800_000_000_000)
        unit.clock.observe(start)
        try await unit.storeRequest("first", expiresAt: start.advanced(by: .seconds(600)))
        try await unit.storeRequest("second", expiresAt: start.advanced(by: .seconds(1_200)))

        // Act
        let secondAfterFirst = try await unit.withDeadlines {
            unit.continuous.advance(by: .seconds(600))
            try await unit.waitForPhase("first", "the first request times out") { $0 == .done(.timedOut) }
            let second = try await unit.phase("second")
            unit.continuous.advance(by: .seconds(600))
            try await unit.waitForPhase("second", "the second request times out") { $0 == .done(.timedOut) }
            return second
        }

        // Assert
        #expect(try await unit.phase("first") == .done(.timedOut))
        guard case .requested = secondAfterFirst else {
            Issue.record("the second request ended before its deadline: \(String(describing: secondAfterFirst))")
            return
        }
        #expect(try await unit.phase("second") == .done(.timedOut))
    }

    /// The timer starts before any response carried the homeserver's time, as an owner does after a handover,
    /// with a request whose deadline already passed. Once a response's `Date` is observed and the first segment
    /// commits, the request ends timed out at once, without the clock moving.
    @Test func newOwnerCommitsAPassedDeadlineAfterItsFirstResponse() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        let firstResponse = ServerInstant(milliseconds: 1_800_000_000_000)
        try await unit.storeRequest("expired", expiresAt: firstResponse.advanced(by: .seconds(-30)))

        // Act
        try await unit.withDeadlines {
            unit.clock.observe(firstResponse)
            try await unit.commitSomething()
            try await unit.waitForPhase("expired", "the expired request times out") { $0 == .done(.timedOut) }
        }

        // Assert
        #expect(try await unit.phase("expired") == .done(.timedOut))
        #expect(unit.continuous.now.offset == .zero)
    }

    /// The timer is already waiting with no flow at all when a request arrives due in 5 minutes: the request's
    /// write re-arms it, and the request ends at its deadline.
    @Test func flowStoredWhileTheTimerWaitsRearmsIt() async throws {
        // Arrange
        let unit = try await DeadlineUnit.make()
        let start = ServerInstant(milliseconds: 1_800_000_000_000)
        unit.clock.observe(start)

        // Act
        try await unit.withDeadlines {
            try await unit.storeRequest("late", expiresAt: start.advanced(by: .seconds(300)))
            unit.continuous.advance(by: .seconds(300))
            try await unit.waitForPhase("late", "the late request times out") { $0 == .done(.timedOut) }
        }

        // Assert
        #expect(try await unit.phase("late") == .done(.timedOut))
    }

    /// A request due an hour from now times out when the process clock moves the hour, in a timer commit that begins
    /// at the moved instant (backbone 3.7, CR-W6-4), never at the system clock behind the injected one.
    @Test func timeoutCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = TrustCommitProbe()
        let unit = try await DeadlineUnit.make(projections: [probe])
        let start = ServerInstant(milliseconds: 1_800_000_000_000)
        unit.clock.observe(start)
        try await unit.storeRequest("hour", expiresAt: start.advanced(by: .seconds(3_600)))
        let begin = unit.continuous.continuousInstant

        // Act
        try await unit.withDeadlines {
            unit.continuous.advance(by: .seconds(3_600))
            try await unit.waitForPhase("hour", "the request times out") { $0 == .done(.timedOut) }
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
        let start = ServerInstant(milliseconds: 1_800_000_000_000)
        unit.clock.observe(start)
        try await unit.storeAwaitingSecrets(
            "self", verifier: try DeviceId("OTHERDEV"), requested: [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning],
            received: [.crossSigningSelfSigning], selfSignature: .confirmed, expiresAt: start.advanced(by: .seconds(600)))

        // Act
        try await unit.withDeadlines {
            unit.continuous.advance(by: .seconds(600))
            try await unit.waitForPhase("self", "the self-verification ends") { if case .done = $0 { true } else { false } }
        }

        // Assert
        #expect(try await unit.phase("self") == .done(.verifiedWithoutSecrets(missing: [.crossSigningMaster, .crossSigningUserSigning])))
    }
}
