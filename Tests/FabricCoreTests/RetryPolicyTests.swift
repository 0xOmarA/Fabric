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
            case .userVisible, .roomSend: 60
            case .bestEffort: 600
            case .maintenance: 3_600
            }
        let backoff: Duration = .seconds(min(cap, Int64(1) << min(attempt, 30)))
        let exhausted = (profile == .bestEffort || profile == .roomSend) && attempt >= 8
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
        #expect(cases.count == 16 * 5 * 8 * 2)
        #expect(mismatches.isEmpty, "\(mismatches.prefix(3))")
    }

    /// The backoff follows backbone 4.6's `jitter × min(cap, 1 s × 2^attempt)`: the first retry waits 2 s,
    /// jitter scales the delay, the cap bounds it, random jitter stays within (0, 1] of the bound, and
    /// invalid inputs are typed errors.
    @Test func jitterScalesTheBackoffAndCapsBoundIt() throws {
        // Arrange
        let half = try Jitter(0.5)
        let fourth = try RetryAttempt(4)

        // Act
        let first = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none)
        let early = RetryPolicy.backoff(profile: .userVisible, attempt: try RetryAttempt(3), jitter: half)
        let capped = RetryPolicy.backoff(profile: .userVisible, attempt: try RetryAttempt(20), jitter: half)
        let random = (0..<200).map { _ in RetryPolicy.backoff(profile: .maintenance, attempt: fourth, jitter: .random()) }

        // Assert
        #expect(first == .seconds(2))
        #expect(early == .seconds(4))
        #expect(capped == .seconds(30))
        #expect(random.allSatisfy { $0 > .zero && $0 <= .seconds(16) })
        #expect(throws: RetryValueError.jitterOutOfRange(0)) { try Jitter(0) }
        #expect(throws: RetryValueError.attemptBelowOne(0)) { try RetryAttempt(0) }
    }

    /// Each retry profile states its backoff cap and when it gives up, as the backbone 4.6 profile table states: only
    /// typing-like work and room sends stop retrying transient failures.
    @Test func profilesStateTheirCapAndWhenTheyGiveUp() {
        // Arrange
        let profiles = RetryProfile.allCases

        // Act
        let caps = profiles.map(\.cap)
        let giveUps = profiles.map(\.giveUp)

        // Assert
        #expect(profiles == [.mustSucceed, .userVisible, .roomSend, .bestEffort, .maintenance])
        #expect(caps == [.seconds(300), .seconds(60), .seconds(60), .seconds(600), .seconds(3_600)])
        #expect(giveUps == [.never, .never, .afterAttempts(8), .afterAttempts(8), .never])
    }

    /// A room send stops retrying a server that keeps failing (502s, lost answers, malformed answers) after its 8th
    /// counted attempt, and the worst-case backoff before that give-up (full jitter) stays under 240 s, so the message
    /// is marked unsent within the spec's recommended 5 minutes (`instant_messaging.md` 143 to 147); being offline and
    /// being rate limited never count toward it.
    @Test func roomSendGivesUpOnTransientFailuresWithinFiveMinutes() throws {
        // Arrange
        let transient: [FailureClass] = [.serverTransient, .outcomeUnknown, .protocolViolation]
        let attempts = try (1...8).map { try RetryAttempt($0) }
        let fortieth = try RetryAttempt(40)

        // Act
        let decisions = transient.map { failure in
            attempts.map { RetryPolicy.decide(failure, profile: .roomSend, attempt: $0, idempotency: .idempotent, jitter: .none) }
        }
        let worstCase = attempts.dropLast().map { RetryPolicy.backoff(profile: .roomSend, attempt: $0, jitter: .none) }
            .reduce(Duration.zero, +)
        let offline = attempts.map { RetryPolicy.decide(.connectivity, profile: .roomSend, attempt: $0, idempotency: .idempotent, jitter: .none) }
        let limited = RetryPolicy.decide(
            .rateLimited(retryAfter: .seconds(9)), profile: .roomSend, attempt: fortieth, idempotency: .idempotent, jitter: .none)

        // Assert
        for decided in decisions {
            #expect(decided.dropLast().allSatisfy { if case .retry = $0 { true } else { false } })
            #expect(decided.last == .giveUp)
        }
        #expect(worstCase == .seconds(182))
        #expect(worstCase <= .seconds(240))
        #expect(offline.allSatisfy { $0 == .waitForConnectivity })
        #expect(limited == .retry(after: .seconds(9)))
    }

    /// Joins, uploads and settings keep the `userVisible` profile, which never gives up on a transient failure however
    /// many attempts failed.
    @Test func userVisibleStillNeverGivesUp() throws {
        // Arrange
        let attempts = try [1, 8, 9, 100].map { try RetryAttempt($0) }

        // Act
        let decided = attempts.map { RetryPolicy.decide(.serverTransient, profile: .userVisible, attempt: $0, idempotency: .idempotent, jitter: .none) }

        // Assert
        #expect(decided == [.retry(after: .seconds(2)), .retry(after: .seconds(60)), .retry(after: .seconds(60)), .retry(after: .seconds(60))])
    }

    /// Failure class names are written to the store, so every class has its own stable spelling and the
    /// spellings cover `FailureClassName` exactly.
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
