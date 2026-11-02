import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The local part of a backup version change as counted work (C72, EI 1.33 "Backup: local part of a version change
/// with 400,000 sessions: under 1 ms (one row)"; docs/TESTING.md rule 4): a change of version writes one row, the
/// backup state, and never touches the sessions, whose eligibility follows from the generation they were uploaded
/// to. The steps of recording a change are therefore the same however many sessions the store holds.
@Suite(.scratchDirectory)
struct BackupVersionChangeWorkTests {
    /// Version changes recorded per store.
    static let changes = 21

    /// With 1,000 and then 40,000 sessions held by the backup, each of 21 version changes writes exactly one row in
    /// the same SQLite steps on both stores (within two steps for the deeper session index), and every session stays
    /// eligible afterwards.
    @Test func versionChangesWriteOneRowInStepsEqualAtOneThousandAndFortyThousandSessions() async throws {
        // Arrange
        var stores: [Int: BackupUnitStore] = [:]
        for sessions in [1_000, 40_000] {
            let store = try await BackupUnitStore.with(sessions: Int64(sessions), uploadedTo: 1)
            let initial = try BackupUnitStore.version("0", publicKey: "k0")
            try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
                try BackupStateStore.recordRead(.known(initial), trust: .keyMatchesTrustedKey, in: &txn)
            }
            stores[sessions] = store
        }
        let versions = try (1...Self.changes).map { try BackupUnitStore.version(String($0), publicKey: "k\($0)") }
        var changedRows: [Int: [Int64]] = [:]
        var eligible: [Int: Int64] = [:]

        // Act
        let verdict = try await WorkScaling.expectIndependent(sizes: [1_000, 40_000], tolerance: 2 * Int64(Self.changes)) { sessions in
            let store = try #require(stores[sessions])
            var steps: Int64 = 0
            for version in versions {
                let sample = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
                    let changesBefore = try BackupUnitStore.totalChanges(in: txn)
                    let stepsBefore = txn.statementSteps
                    try BackupStateStore.recordRead(.known(version), trust: .untrusted, in: &txn)
                    let stepsAfter = txn.statementSteps
                    return VersionChangeSample(steps: stepsAfter - stepsBefore, changedRows: try BackupUnitStore.totalChanges(in: txn) - changesBefore)
                }.value
                changedRows[sessions, default: []].append(sample.changedRows)
                steps += sample.steps
            }
            eligible[sessions] = try await CryptoStore.read(try store.bound.fixture.readers()) { txn throws(StoreFailure) in
                try BackupEligibility.count(generation: try BackupStateStore.current(in: txn).generation, in: txn)
            }
            return steps
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(changedRows[1_000] == Array(repeating: 1, count: Self.changes))
        #expect(changedRows[40_000] == Array(repeating: 1, count: Self.changes))
        #expect(eligible == [1_000: 1_000, 40_000: 40_000])
    }
}

/// One recorded version change.
private struct VersionChangeSample: Sendable {
    /// The SQLite steps of the recording.
    let steps: Int64
    /// Rows it changed.
    let changedRows: Int64
}
