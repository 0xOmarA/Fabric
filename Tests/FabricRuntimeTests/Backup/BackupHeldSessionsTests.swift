import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// The count `resetBackup`'s keys-held check compares with the server's (EI 1.27, C73): the stored sessions known to
/// be in a version are those marked with the current generation while that version is the current one. A count that
/// is too low turns every ordinary reset into a consent prompt; one that is too high lets a reset delete keys this
/// device lacks.
@Suite(.scratchDirectory)
struct BackupHeldSessionsTests {
    /// Seven sessions marked by generation 1 while version "1" is current at generation 1: all seven are held in it.
    @Test func sessionsMarkedByTheCurrentGenerationAreHeldInTheCurrentVersion() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 7, uploadedTo: 1)
        let first = try BackupUnitStore.version("1", publicKey: "first")
        let version = try BackupVersionID("1")

        // Act
        let held = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
            return try BackupProgressRows.sessionsHeld(in: version, in: txn)
        }.value

        // Assert
        #expect(held == 7)
    }

    /// Seven sessions marked by generation 1, then the server's version changed to "2" (generation 2): none is held in
    /// "2", which they were never uploaded to, and none is counted for "1", which is no longer the current version.
    @Test func sessionsOfAnEarlierGenerationAreHeldInNoVersion() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 7, uploadedTo: 1)
        let first = try BackupUnitStore.version("1", publicKey: "first")
        let second = try BackupUnitStore.version("2", publicKey: "second")
        let versions = [try BackupVersionID("1"), try BackupVersionID("2")]
        try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
        }

        // Act
        let held = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(second), trust: .keyMatchesTrustedKey, in: &txn)
            var counts: [Int64] = []
            for version in versions {
                counts.append(try BackupProgressRows.sessionsHeld(in: version, in: txn))
            }
            return counts
        }.value

        // Assert
        #expect(held == [0, 0])
    }

    /// Seven sessions marked by generation 1 while version "1" is current at generation 1: none is held in version
    /// "2", which is not the current version, although every mark equals the current generation (a count that ignores
    /// the version it is asked about would report all seven, and `resetBackup` would replace a version believing this
    /// device holds keys it never uploaded there).
    @Test func sessionsOfTheCurrentGenerationAreNotHeldInAnotherVersion() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 7, uploadedTo: 1)
        let first = try BackupUnitStore.version("1", publicKey: "first")
        let versions = [try BackupVersionID("2"), try BackupVersionID("1")]

        // Act
        let counts = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
            var counts: [Int64] = []
            for version in versions {
                counts.append(try BackupProgressRows.sessionsHeld(in: version, in: txn))
            }
            return counts + [try BackupStateStore.current(in: txn).generation.value]
        }.value

        // Assert
        #expect(counts == [0, 7, 1])
    }

    /// Seven sessions never uploaded while version "1" is current: none is held in it.
    @Test func sessionsNeverUploadedAreNotHeld() async throws {
        // Arrange
        let store = try await BackupUnitStore.with(sessions: 7, uploadedTo: nil)
        let first = try BackupUnitStore.version("1", publicKey: "first")
        let version = try BackupVersionID("1")

        // Act
        let held = try await CryptoStore.write(store.bound.writer) { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(first), trust: .keyMatchesTrustedKey, in: &txn)
            return try BackupProgressRows.sessionsHeld(in: version, in: txn)
        }.value

        // Assert
        #expect(held == 0)
    }
}
