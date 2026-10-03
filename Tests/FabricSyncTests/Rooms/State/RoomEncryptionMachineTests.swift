import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import Testing

/// The sticky tri-state's transition function (DC 9.4, C62, C86).
struct RoomEncryptionMachineTests {
    /// Over 10,000 seeded random sequences of observations, once a room is encrypted it stays encrypted with
    /// the settings of its first valid event, a recorded downgrade is never cleared, and `unencrypted` is only
    /// ever reached from `unknown` through a confirmation of absence.
    ///
    /// Weaker oracle: the invariants are DC 9.4's table restated by Fabric's authors; the store-level sequence
    /// in `RoomStateModelTests.encryptionNeverLeavesEncrypted` and the interop test exercise the same rules
    /// through the writer.
    @Test func encryptionMachineNeverLeavesEncryptedOverRandomSequences() throws {
        // Arrange
        var generator = SeededGenerator(seed: 0x5EED_0F_FAB1)
        let settings = [
            EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: try EventNid(1)),
            EncryptionSettings(algorithm: .unknown("org.example.other"), rotation: .specDefaults, event: try EventNid(2)),
        ]
        let confirmation = SnapshotRef(evidence: .fullStateSnapshot, commit: try CommitSeq(3))
        let observations: [EncryptionObservation] = [
            .validEvent(settings[0]), .validEvent(settings[1]), .confirmedAbsent(confirmation), .invalidOrRedacted,
        ]
        let sequences = (0..<10_000).map { _ in
            (0..<Int.random(in: 1...16, using: &generator)).map { _ in observations[Int.random(in: 0..<observations.count, using: &generator)] }
        }

        // Act
        let violations = sequences.compactMap { sequence in EncryptionInvariants.firstViolation(in: sequence) }

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(3))")
        #expect(sequences.count == 10_000)
    }

    /// Every cell of DC 9.4's table.
    @Test func everyObservationFromEveryStateFollowsTheTable() throws {
        // Arrange
        let first = EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: try EventNid(1))
        let second = EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: try EventNid(2))
        let ref = SnapshotRef(evidence: .stateEndpoint404, commit: try CommitSeq(7))
        let later = SnapshotRef(evidence: .fullStateSnapshot, commit: try CommitSeq(9))
        let encrypted = RoomEncryption.encrypted(first, downgrade: .none)
        let downgraded = RoomEncryption.encrypted(first, downgrade: .encryptionStateMissingOrInvalid)
        let cases: [(RoomEncryption, EncryptionObservation, RoomEncryption)] = [
            (.unknown, .validEvent(first), encrypted),
            (.unencrypted(confirmedBy: ref), .validEvent(first), encrypted),
            (encrypted, .validEvent(second), encrypted),
            (.unknown, .confirmedAbsent(ref), .unencrypted(confirmedBy: ref)),
            (.unencrypted(confirmedBy: ref), .confirmedAbsent(later), .unencrypted(confirmedBy: ref)),
            (encrypted, .confirmedAbsent(ref), downgraded),
            (.unknown, .invalidOrRedacted, .unknown),
            (.unencrypted(confirmedBy: ref), .invalidOrRedacted, .unknown),
            (encrypted, .invalidOrRedacted, downgraded),
            (downgraded, .validEvent(second), downgraded),
        ]

        // Act
        let results = cases.map { $0.0.observing($0.1) }

        // Assert
        #expect(results == cases.map(\.2))
    }
}

/// The invariants of the sticky tri-state, checked along one sequence.
private enum EncryptionInvariants {
    /// A description of the first step that breaks an invariant, or `nil`.
    static func firstViolation(in sequence: [EncryptionObservation]) -> String? {
        var state = RoomEncryption.unknown
        for (index, observation) in sequence.enumerated() {
            let next = state.observing(observation)
            switch (state, next) {
            case (.encrypted(let before, let wasDowngraded), .encrypted(let after, let isDowngraded)):
                if before != after || (wasDowngraded == .encryptionStateMissingOrInvalid && isDowngraded == .none) {
                    return "step \(index): \(state) -> \(next)"
                }
            case (.encrypted, _):
                return "step \(index): left encrypted: \(state) -> \(next)"
            case (.unencrypted, .unencrypted), (.unknown, .unknown), (_, .encrypted):
                break
            case (.unknown, .unencrypted):
                guard case .confirmedAbsent = observation else {
                    return "step \(index): unencrypted without a confirmation"
                }
            case (.unencrypted, .unknown):
                guard case .invalidOrRedacted = observation else {
                    return "step \(index): unencrypted became unknown without an invalid event"
                }
            }
            state = next
        }
        return nil
    }
}

/// SplitMix64, so the random sequences are the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
