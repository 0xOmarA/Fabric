import FabricAPI
import FabricCore
@testable import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// A confirmed `m.key_backup` patch of an identity operation is the local backup preference at once (spec "Server-side
/// key backups": turning backup on MUST write `enabled: true`, turning it off `enabled: false`; EI 1.27; the A50 repair
/// R196): `enableBackup`'s flag phase turns a preference another client had turned off back on, and `disableBackup`'s
/// turns it off, in the transaction that confirms the flag, so uploads follow the user's choice before the document's
/// echo comes back by sync. Each test enters the operation at the program index whose phase writes the flag, found in
/// the program itself, and checks that the confirmation moves on to the phase after it.
@Suite(.scratchDirectory)
struct ConfirmedBackupFlagTests {
    /// `enableBackup`'s confirmed `enabled: true`, over a preference another client's flag (mirrored by sync) left
    /// `disabled`, turns the preference on and moves to the program's last phase.
    @Test func enableBackupsConfirmedFlagTurnsAnotherClientsDisabledPreferenceOn() async throws {
        // Arrange
        let flag = try FlagPhase(kind: .enableBackup, group: .enableBackupPreference, value: .enabled)
        let unit = try await KeyBackupUnit.make()
        try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.disabled, in: &txn) }

        // Act
        let reached = try await flag.confirm(in: unit)
        let state = try await unit.state()

        // Assert
        #expect(reached == flag.following)
        #expect(state.preference == .enabled)
    }

    /// `disableBackup`'s confirmed `enabled: false`, over an enabled preference, turns the preference off and moves to
    /// the program's last phase.
    @Test func disableBackupsConfirmedFlagTurnsAnEnabledPreferenceOff() async throws {
        // Arrange
        let flag = try FlagPhase(kind: .disableBackup, group: .disableBackupPreference, value: .disabled)
        let unit = try await KeyBackupUnit.make()
        try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.enabled, in: &txn) }

        // Act
        let reached = try await flag.confirm(in: unit)
        let state = try await unit.state()

        // Assert
        #expect(reached == flag.following)
        #expect(state.preference == .disabled)
    }

    /// The user turns backup off and `disableBackup` confirms it; a sync answer to a request issued before that
    /// confirmation then brings `enabled: true`, the document as it was before the write: it does not turn backup back
    /// on and asks for no version read. An answer to a request issued after it (another device turning backup on later)
    /// applies (the audit's S-6: before, the first answer turned "off" back on until the next sync).
    @Test func aSyncAnswerIssuedBeforeTheConfirmedToggleNeverTurnsItBack() async throws {
        // Arrange
        let flag = try FlagPhase(kind: .disableBackup, group: .disableBackupPreference, value: .disabled)
        let unit = try await KeyBackupUnit.make()
        try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.enabled, in: &txn) }
        let toggles = BackupToggleConfirmations()
        let ingest = KeyBackupPreferenceIngestTests.ingest(
            unit, keyBackup: .applied(BackupPreferences(creator: IntentCreator(kinds: unit.kinds), toggles: toggles)))
        let enabled = try KeyBackupUnit.keyBackupEvents([#"{"enabled":true}"#])
        let issuedBefore = try await unit.write { txn throws(StoreFailure) in try txn.storeMeta().commitSeq }

        // Act
        _ = try await flag.confirm(in: unit, toggles: toggles)
        let readsAfterToggle = try await unit.versionReads()
        try await unit.write { txn throws(StoreFailure) in try ingest.applyAccountData(enabled, issuedAt: issuedBefore, in: &txn) }
        let afterStale = try await unit.state().preference
        let readsAfterStale = try await unit.versionReads()
        let issuedAfter = try await unit.write { txn throws(StoreFailure) in try txn.storeMeta().commitSeq }
        try await unit.write { txn throws(StoreFailure) in try ingest.applyAccountData(enabled, issuedAt: issuedAfter, in: &txn) }
        let afterLater = try await unit.state().preference

        // Assert
        #expect(afterStale == .disabled)
        #expect(readsAfterStale == readsAfterToggle)
        #expect(afterLater == .enabled)
    }
}

/// One operation's `m.key_backup` patch phase, located in its program.
private struct FlagPhase {
    /// The operation.
    let kind: IdentityOperationKind
    /// The flag it writes.
    let value: BackupPreferenceValue
    /// The program index of the phase that writes the flag.
    let index: Int

    /// The flag phase of `kind`: the one program step whose phase is the patch group `group`.
    init(kind: IdentityOperationKind, group: PatchGroup, value: BackupPreferenceValue) throws {
        let program = OperationProgram.steps(for: kind)
        let found = program.indices.filter { position in
            guard case .patches(let patches, _, _) = program[position].phase else {
                return false
            }
            return patches == group
        }
        self.kind = kind
        self.value = value
        index = try #require(found.first)
    }

    /// The position a confirmed flag moves the operation to: the phase after the flag's, which is the program's last.
    var following: ReachedPhase {
        ReachedPhase(position: .main(index + 1), phase: .finish)
    }

    /// Confirms the flag over a fetched copy that already shows it, in one write of `unit`'s store, and returns where
    /// the operation goes next (`nil` for any result but `.next(.plan, ...)`).
    func confirm(in unit: KeyBackupUnit, toggles: BackupToggleConfirmations = BackupToggleConfirmations()) async throws -> ReachedPhase? {
        let context = IdentityOperationContext(
            device: unit.own, sender: UnreachableServer(), editing: AppliedSecretEditing(), backupJobs: BackupJobs(),
            progress: UnusedBackupProgress(), creator: IntentCreator(kinds: unit.kinds), backupToggles: toggles)
        let payload = IdentityOperationPayload(operation: IntentID.random(), kind: kind).entering(.main(index))
        let progress = PatchProgress(patches: [.keyBackup(value)], index: 0, document: .unfetched, rounds: 0)
        let document = JSONObject(members: [JSONObject.Member(key: "enabled", value: .bool(value == .enabled))])
        let kind = kind
        return try await unit.write { txn throws(StoreFailure) -> ReachedPhase? in
            let step = try PatchSteps(context: context).fetched(.present(document), progress, payload, in: &txn)
            guard case .next(.plan, let next) = step else {
                return nil
            }
            let program = OperationProgram.steps(for: kind)
            guard case .main(let reached) = next.position else {
                return ReachedPhase(position: next.position, phase: nil)
            }
            return ReachedPhase(position: next.position, phase: program.indices.contains(reached) ? program[reached].phase : nil)
        }
    }
}

/// Where a confirmed flag moved an operation: its position and the program phase there.
private struct ReachedPhase: Equatable, Sendable {
    /// The position.
    let position: OperationPosition
    /// The program phase at it, `nil` outside the program.
    let phase: Phase?
}

/// Secret-storage editing whose merge finds every patch already applied, as a fetched copy that shows the flag does.
private struct AppliedSecretEditing: SecretStorageEditing {
    /// Never fetched.
    func fetchLatest(_ document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) -> DocumentCopy {
        throw .classified(.localFault)
    }

    /// Already applied.
    func merge(_ patch: SecretStoragePatch, onto latest: DocumentCopy) -> PatchMerge {
        .alreadyApplied
    }

    /// Never put.
    func put(_ write: DocumentWrite, to document: SecretStorageDocument, trace: TraceID) async throws(RemoteFailure) {
        throw .classified(.localFault)
    }

    /// Applied.
    func isApplied(_ patch: SecretStoragePatch, in latest: DocumentCopy) -> Bool {
        true
    }
}
