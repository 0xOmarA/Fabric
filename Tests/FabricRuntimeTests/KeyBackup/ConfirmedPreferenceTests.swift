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
/// R196): `enableBackup`'s step 10 turns a preference another client had turned off back on, and `disableBackup`'s step
/// turns it off, in the transaction that confirms the flag, so uploads follow the user's choice before the document's
/// echo comes back by sync.
@Suite(.scratchDirectory)
struct ConfirmedPreferenceTests {
    /// Each operation's flag patch, confirmed over a store whose preference says the opposite (as another client's flag
    /// mirrored by sync left it), sets the preference to the flag and moves the operation on.
    @Test(arguments: [FlagCase.enableAfterAnotherClientDisabled, .disableAfterEnabled])
    func aConfirmedFlagPatchSetsTheLocalPreference(_ flag: FlagCase) async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let context = IdentityOperationContext(
            device: unit.own, sender: UnreachableServer(), editing: AppliedSecretEditing(), backupJobs: BackupJobs(),
            progress: UnusedBackupProgress(), creator: IntentCreator(kinds: unit.kinds))
        let payload = flag.payload
        let progress = PatchProgress(patches: [.keyBackup(flag.value)], index: 0, document: .unfetched, rounds: 0)
        let starting = flag.starting
        try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(starting, in: &txn) }

        // Act
        let movedOn = try await unit.write { txn throws(StoreFailure) -> Bool in
            let step = try PatchSteps(context: context).fetched(.present(flag.document), progress, payload, in: &txn)
            guard case .next = step else {
                return false
            }
            return true
        }
        let state = try await unit.state()

        // Assert
        #expect(movedOn)
        #expect(state.preference == flag.expected)
    }
}

/// One operation's flag patch and the preference it finds.
struct FlagCase: Sendable, CustomTestStringConvertible {
    /// The operation.
    let kind: IdentityOperationKind
    /// The index of its flag phase in its program.
    let phase: Int
    /// The flag it writes.
    let value: BackupPreferenceValue
    /// The preference before the patch is confirmed.
    let starting: BackupPreference
    /// The preference after.
    let expected: BackupPreference

    /// `enableBackup` after another client turned backup off.
    static let enableAfterAnotherClientDisabled = FlagCase(kind: .enableBackup, phase: 10, value: .enabled, starting: .disabled, expected: .enabled)
    /// `disableBackup` while backup is on.
    static let disableAfterEnabled = FlagCase(kind: .disableBackup, phase: 0, value: .disabled, starting: .enabled, expected: .disabled)

    /// The operation's payload at its flag phase.
    var payload: IdentityOperationPayload {
        IdentityOperationPayload(operation: IntentID.random(), kind: kind).entering(.main(phase))
    }

    /// The server's copy that shows the flag.
    var document: JSONObject {
        JSONObject(members: [JSONObject.Member(key: "enabled", value: .bool(value == .enabled))])
    }

    /// The case's name in the test report.
    var testDescription: String {
        "\(kind) \(starting) -> \(expected)"
    }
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
