import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// The local part of a backup version change against a large store (C72, EI 1.33 "Backup: local part of a
/// version change with 400,000 sessions: under 1 ms (one row)"; FabricBench `backupVersionChange400kSessions`).
/// A release-build budget, run by `scripts/test.sh bench`.
@Suite(.scratchDirectory, .serialized)
struct BackupVersionChangeBudgetTests {
    /// The local budget of one version change, excluding the commit's fsync (BB F4).
    static let budget = Duration.milliseconds(1)

    /// With 400,000 sessions held by the backup, 21 version changes each write one row and the median of their
    /// recording statements stays under 1 ms; every change leaves all 400,000 sessions eligible.
    @Test func backupVersionChangeIsConstantTime() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 400_000, uploadedTo: 1)
        let initial = try BackupUnitStore.version("0", publicKey: "k0")
        try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(initial), trust: .keyMatchesTrustedKey, in: &txn)
        }
        let versions = try (1...21).map { try BackupUnitStore.version(String($0), publicKey: "k\($0)") }

        // Act
        var samples: [VersionChangeSample] = []
        for version in versions {
            let sample = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
                let changesBefore = try BackupUnitStore.totalChanges(in: txn)
                let clock = ContinuousClock()
                let start = clock.now
                try BackupStateStore.recordRead(.known(version), trust: .untrusted, in: &txn)
                let elapsed = clock.now - start
                return VersionChangeSample(elapsed: elapsed, changedRows: try BackupUnitStore.totalChanges(in: txn) - changesBefore)
            }.value
            samples.append(sample)
        }
        let eligible = try await CryptoStore.read(try store.bound.fixture.readers()) { txn throws(StoreFailure) in
            try BackupEligibility.count(generation: try BackupStateStore.current(in: txn).generation, in: txn)
        }

        // Assert
        let median = samples.map(\.elapsed).sorted()[samples.count / 2]
        #expect(samples.allSatisfy { $0.changedRows == 1 })
        #expect(median < Self.budget)
        #expect(eligible == 400_000)
    }
}

/// One timed version change.
private struct VersionChangeSample: Sendable {
    /// The recording statement's time.
    let elapsed: Duration
    /// Rows it changed.
    let changedRows: Int64
}
