import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// The backup generation (C72; EI 1.27): a version change is one write to `backup_state`, never a rewrite of
/// the sessions, and it makes every session eligible for the new version at once.
@Suite(.scratchDirectory)
struct BackupVersionChangeTests {
    /// 10,000 sessions held by the backup of generation 1; the server's version changes. The recording
    /// transaction changes exactly one row (`backup_state`), the generation becomes 2, every session is
    /// eligible, and the `backed_up_gen` column is exactly as before.
    @Test func newVersionMakesEverySessionEligibleWithoutWritingSessionRows() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 10_000, uploadedTo: 1)
        let first = try BackupUnitStore.version("1", publicKey: "first")
        let second = try BackupUnitStore.version("2", publicKey: "second")
        try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
        }

        // Act
        let observed = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            let sumBefore = try BackupUnitStore.generationSum(in: txn)
            let changesBefore = try BackupUnitStore.totalChanges(in: txn)
            let change = try BackupStateStore.recordRead(.known(second), trust: .untrusted, in: &txn)
            return VersionChangeObservation(
                change: change, changedRows: try BackupUnitStore.totalChanges(in: txn) - changesBefore,
                sumBefore: sumBefore, sumAfter: try BackupUnitStore.generationSum(in: txn),
                generation: try BackupStateStore.current(in: txn).generation.value,
                eligible: try BackupEligibility.count(generation: try BackupStateStore.current(in: txn).generation, in: txn))
        }.value

        // Assert
        #expect(observed.change == .newVersion)
        #expect(observed.changedRows == 1)
        #expect(observed.sumAfter == observed.sumBefore)
        #expect(observed.sumBefore == 10_000)
        #expect(observed.generation == 2)
        #expect(observed.eligible == 10_000)
    }

    /// Reading the same version again keeps the generation, so nothing becomes eligible again.
    @Test func sameVersionReadKeepsGenerationAndEligibility() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 100, uploadedTo: 1)
        let first = try BackupUnitStore.version("1", publicKey: "first")
        try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
        }

        // Act
        let observed = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            let change = try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
            let state = try BackupStateStore.current(in: txn)
            return SameVersionObservation(
                change: change, generation: state.generation.value, eligible: try BackupEligibility.count(generation: state.generation, in: txn))
        }.value

        // Assert
        #expect(observed == SameVersionObservation(change: .sameVersion, generation: 1, eligible: 0))
    }
}

/// What a version change did, read in its transaction.
private struct VersionChangeObservation: Sendable {
    /// The recorded change.
    let change: BackupVersionChange
    /// Rows SQLite counted as changed by it.
    let changedRows: Int64
    /// The `backed_up_gen` sum before.
    let sumBefore: Int64
    /// The `backed_up_gen` sum after.
    let sumAfter: Int64
    /// The generation after.
    let generation: Int64
    /// Sessions eligible after.
    let eligible: Int64
}

/// What reading the same version again did.
private struct SameVersionObservation: Sendable, Equatable {
    /// The recorded change.
    let change: BackupVersionChange
    /// The generation after.
    let generation: Int64
    /// Sessions eligible after.
    let eligible: Int64
}
