import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The `m.key_backup` writes of the identity operations (spec "Server-side key backups": turning backup on MUST write
/// `enabled: true`, turning it off `enabled: false`; EI 1.27, 1.28; the A50 repair R196), planned by the production
/// program and planner, and the version read `adoptIdentity` makes with the secrets (the A49 repair R202).
@Suite(.scratchDirectory)
struct BackupPreferenceProgramTests {
    /// `enableBackup`'s step 10 plans exactly the patch `m.key_backup` `{enabled: true}`.
    @Test func enableBackupProgramPlansTheEnabledPreference() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let groups = Self.patchGroups(of: .enableBackup)
        let payload = IdentityOperationPayload(operation: IntentID.random(), kind: .enableBackup)

        // Act
        let planned = try await unit.write { txn throws(StoreFailure) in
            try Self.planned(PatchGroup.enableBackupPreference, for: payload, in: txn)
        }

        // Assert
        #expect(groups.last == .enableBackupPreference)
        #expect(planned == [.keyBackup(.enabled)])
    }

    /// `disableBackup` is one patch phase and the end: the phase plans exactly `m.key_backup` `{enabled: false}`, and
    /// nothing in the program reads, creates, signs or deletes a backup version or touches `m.megolm_backup.v1`.
    @Test func disableBackupProgramPlansOnlyTheDisabledPreference() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let program = OperationProgram.steps(for: .disableBackup)
        let payload = IdentityOperationPayload(operation: IntentID.random(), kind: .disableBackup)

        // Act
        let planned = try await unit.write { txn throws(StoreFailure) in
            try Self.planned(PatchGroup.disableBackupPreference, for: payload, in: txn)
        }

        // Assert
        #expect(program == [ProgramStep(1, .patches(.disableBackupPreference, resume: .refetch, onPrecondition: .fault)), ProgramStep(2, .finish)])
        #expect(planned == [.keyBackup(.disabled)])
    }

    /// The new kind keeps every earlier persisted code and adds its own after them, and its tagged form round-trips.
    @Test func disableBackupIsAppendedToThePersistedKinds() throws {
        // Arrange
        let kind = IdentityOperationKind.disableBackup

        // Act
        let decoded = try IdentityOperationKind(json: try JSONDocument.parse(kind.jsonValue().encoded()).root)

        // Assert
        #expect(decoded == kind)
        #expect(kind.code.rawValue == 9)
        #expect(IdentityOperationCode.allCases.map(\.rawValue) == Array(1...10))
        #expect(kind.jsonValue() == ["disableBackup"])
    }

    /// `adoptIdentity` reads the server's backup version with the secrets, before the own keys, so the unlock decides from
    /// a fresh read rather than a store that has never read one.
    @Test func adoptionReadsTheBackupVersionWithTheSecrets() {
        // Arrange
        let kind = CheckKind.unlockSecrets

        // Act
        let reads = OperationChecks.reads(of: kind)

        // Assert
        #expect(reads == SecretName.held.map { CheckRead.document(.secret($0)) } + [.version, .ownKeys])
    }

    /// The patch groups of `kind`'s program, in order.
    static func patchGroups(of kind: IdentityOperationKind) -> [PatchGroup] {
        OperationProgram.steps(for: kind).compactMap { step in
            guard case .patches(let group, _, _) = step.phase else {
                return nil
            }
            return group
        }
    }

    /// The patches the planner plans for `group`; a fault plans none.
    static func planned(_ group: PatchGroup, for payload: IdentityOperationPayload, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [SecretStoragePatch]?
    {
        switch try PatchPlanner.plan(group, for: payload, material: .empty, in: txn) {
        case .patches(let patches): patches
        case .fault: nil
        }
    }
}
