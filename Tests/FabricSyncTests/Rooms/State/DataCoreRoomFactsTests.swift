import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricSync
import Testing

/// `DataCoreRoomFacts`, the one mapping of DC's room facts into EI's terms (DC 9.4; 2026-11-15 audit B1, B2). The app's
/// owner, the send tests' harness and the integration tests' devices all build this type, so a field it drops is dropped
/// for every send at once and these tests see it. Until 2026-11-15 the send tests and the integration tests each kept a
/// copy: the first always read the downgrade as none, the rotation limits as the spec defaults and every plaintext room as
/// confirmed by a complete snapshot; the second answered no state refresh for every room.
struct DataCoreRoomFactsTests {
    /// Every evidence behind `unencrypted` keeps its kind: the state endpoint's answers read `stateEndpoint`, a snapshot or
    /// stream event `completeSnapshot`, and the commit is kept. A new evidence fails here until it is listed.
    @Test(arguments: EncryptionEvidence.allCases) func theEvidenceOfAPlaintextRoomIsKept(_ evidence: EncryptionEvidence) throws {
        // Arrange
        let commit = try CommitSeq(17)
        let expected: PlaintextEvidence =
            switch evidence {
            case .stateEndpoint404, .stateEndpointEvent: .stateEndpoint
            case .initialSyncSnapshot, .fullStateSnapshot, .streamStateEvent, .createdWithInitialState: .completeSnapshot
            }

        // Act
        let fact = DataCoreRoomFacts.fact(.unencrypted(confirmedBy: SnapshotRef(evidence: evidence, commit: commit)))

        // Assert
        #expect(fact == .unencrypted(confirmedBy: PlaintextConfirmation(evidence: expected, commit: commit)))
    }

    /// An encrypted room keeps its algorithm, both rotation limits as the event stated them, and its downgrade.
    @Test(arguments: DowngradeObservation.allCases) func anEncryptedRoomKeepsItsRotationLimitsAndItsDowngrade(_ downgrade: DowngradeObservation) throws {
        // Arrange
        let settings = EncryptionSettings(
            algorithm: .megolmV1, rotation: MegolmRotation(period: .declared(3_600_000), messages: .declared(7)), event: try EventNid(41))
        let expected: EncryptionDowngrade =
            switch downgrade {
            case .none: .none
            case .encryptionStateMissingOrInvalid: .stateMissingOrInvalid
            }

        // Act
        let fact = DataCoreRoomFacts.fact(.encrypted(settings, downgrade: downgrade))

        // Assert
        #expect(
            fact == .encrypted(RoomEncryptionParameters(algorithm: .megolmV1, period: .declared(3_600_000), messages: .declared(7)), downgrade: expected))
    }

    /// Limits the event did not state read as the spec defaults, and a room never seen reads unknown.
    @Test func unstatedLimitsAreTheSpecDefaultsAndAnUnseenRoomIsUnknown() throws {
        // Arrange
        let settings = EncryptionSettings(algorithm: .megolmV1, rotation: .specDefaults, event: try EventNid(42))

        // Act
        let encrypted = DataCoreRoomFacts.fact(.encrypted(settings, downgrade: .none))
        let unseen = DataCoreRoomFacts.fact(.unknown)

        // Assert
        #expect(encrypted == .encrypted(RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .specDefault), downgrade: .none))
        #expect(unseen == .unknown)
    }
}
