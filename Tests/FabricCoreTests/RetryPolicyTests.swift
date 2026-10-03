import FabricCore
import Testing

/// The central retry policy (backbone 4.6).
struct RetryPolicyTests {
    /// Every failure class with a representative payload.
    private static let classes: [FailureClass] = [
        .connectivity, .outcomeUnknown, .rateLimited(retryAfter: .seconds(30)), .rateLimited(retryAfter: nil),
        .rateLimited(retryAfter: .seconds(7_200)), .serverTransient, .protocolViolation, .storageTransient, .storageFull,
        .credentialsRejected, .sessionEnded, .needsUser, .permanent, .ownershipLost, .storageFatal, .localFault,
    ]

    /// The decision the backbone 4.6 table prescribes, written out independently of the implementation.
    private func expected(
        _ failure: FailureClass, profile: RetryProfile, attempt: Int, idempotency: RequestIdempotency
    ) -> RetryDecision {
        let cap: Int64 =
            switch profile {
            case .mustSucceed: 300
            case .userVisible: 60
            case .bestEffort: 600
            case .maintenance: 3_600
            }
        let backoff: Duration = .seconds(min(cap, Int64(1) << min(attempt - 1, 30)))
        let exhausted = profile == .bestEffort && attempt >= 8
        switch failure {
        case .connectivity: return .waitForConnectivity
        case .rateLimited(.some(let delay)): return .retry(after: min(delay, .seconds(3_600)))
        case .rateLimited(.none): return .retry(after: .seconds(5))
        case .outcomeUnknown, .protocolViolation:
            if exhausted { return .giveUp }
            return idempotency == .idempotent ? .retry(after: backoff) : .verifyThenRetry(after: backoff)
        case .serverTransient, .storageTransient, .storageFull:
            return exhausted ? .giveUp : .retry(after: backoff)
        case .credentialsRejected: return .waitForCredentials
        case .sessionEnded: return .park(.sessionEnded)
        case .needsUser: return .park(.needsUser)
        case .permanent: return .interpretRejection
        case .ownershipLost: return .abandonOwnership
        case .storageFatal: return .park(.storageUnavailable)
        case .localFault: return .failAsLocalFault
        }
    }

    /// Weaker oracle: the backbone 4.6 table transcribed independently of the implementation, checked for
    /// every failure class, profile, idempotency and a spread of attempts.
    @Test func retryPolicyTableHolds() throws {
        // Arrange
        let attempts = [1, 2, 3, 7, 8, 9, 12, 40]
        let cases = Self.classes.flatMap { failure in
            RetryProfile.allCases.flatMap { profile in
                attempts.flatMap { attempt in
                    [RequestIdempotency.idempotent, .requiresVerification].map { idempotency in
                        (failure, profile, attempt, idempotency)
                    }
                }
            }
        }

        // Act
        let decided = try cases.map { failure, profile, attempt, idempotency in
            RetryPolicy.decide(failure, profile: profile, attempt: try RetryAttempt(attempt), idempotency: idempotency, jitter: .none)
        }

        // Assert
        let wanted = cases.map { failure, profile, attempt, idempotency in
            expected(failure, profile: profile, attempt: attempt, idempotency: idempotency)
        }
        let mismatches = zip(cases, zip(decided, wanted)).filter { $0.1.0 != $0.1.1 }
        #expect(cases.count == 16 * 4 * 8 * 2)
        #expect(mismatches.isEmpty, "\(mismatches.prefix(3))")
    }

    @Test func jitterScalesTheBackoffAndCapsBoundIt() throws {
        // Arrange
        let half = try Jitter(0.5)
        let fourth = try RetryAttempt(4)

        // Act
        let early = RetryPolicy.backoff(profile: .userVisible, attempt: try RetryAttempt(3), jitter: half)
        let capped = RetryPolicy.backoff(profile: .userVisible, attempt: try RetryAttempt(20), jitter: half)
        let random = (0..<200).map { _ in RetryPolicy.backoff(profile: .maintenance, attempt: fourth, jitter: .random()) }

        // Assert
        #expect(early == .seconds(2))
        #expect(capped == .seconds(30))
        #expect(random.allSatisfy { $0 > .zero && $0 <= .seconds(8) })
        #expect(throws: RetryValueError.jitterOutOfRange(0)) { try Jitter(0) }
        #expect(throws: RetryValueError.attemptBelowOne(0)) { try RetryAttempt(0) }
    }

    @Test func profilesStateWhereContinuedFailureIsSurfaced() {
        // Arrange
        let profiles = RetryProfile.allCases

        // Act
        let surfacing = profiles.map(\.surfacing)

        // Assert
        #expect(
            surfacing == [.inHealth(after: .seconds(600)), .retryingAfterAttempts(3), .notSurfaced, .inSettingsProgress])
        #expect(profiles.map(\.giveUp) == [.never, .never, .afterAttempts(8), .never])
    }

    @Test func failureClassNamesArePersistedSpellings() {
        // Arrange
        let classes = Self.classes

        // Act
        let names = Set(classes.map(\.name.rawValue))

        // Assert
        #expect(names.count == FailureClassName.allCases.count)
        #expect(FailureClass.rateLimited(retryAfter: .seconds(1)).name.rawValue == "rateLimited")
    }
}
