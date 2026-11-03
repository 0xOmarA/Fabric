import FabricCore
import FabricCrypto
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import FabricTestTime
import Testing

/// `e2ee.prune` (EI 1.34): the job finds nothing due in a store within its retentions, and removes the published
/// one-time keys beyond the newest 1,000 in one chunk, after which it reports drained.
@Suite(.scratchDirectory)
struct E2EEPruneJobTests {
    /// 1,010 published one-time keys: the first chunk plans their pruning, its commit leaves 1,000, and the next
    /// planning finds nothing due.
    @Test func publishedOneTimeKeysBeyondRetentionArePruned() async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let job = E2EEPruneJob(own: try UserId("@alice:fabric.test"), clock: ObservedHomeserverClock(continuous: ManualClock()))
        let readers = try bound.fixture.readers()
        try await PruneSeeds.publishOneTimeKeys(1_010, writer: bound.writer)

        // Act
        let first = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = first else {
            Issue.record("nothing was due")
            return
        }
        let outcome = try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in try job.commit(plan, in: &txn) }.value
        let remaining = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try PreKeyStore.keys(.oneTime, state: .published, in: snapshot).count
        }
        let second = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }

        // Assert
        #expect(plan.work == [.oneTimeKeys])
        #expect(outcome == .progressed(processed: 1))
        #expect(remaining == 1_000)
        guard case .drained = second else {
            Issue.record("work was still due after the chunk")
            return
        }
    }
}

/// Published one-time keys for the prune tests.
private enum PruneSeeds {
    /// Creates the Olm account and `count` published one-time keys in batches of 50.
    static func publishOneTimeKeys(_ count: Int, writer: FencedWriter) async throws {
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            try OlmAccountStore.create(
                NewOlmAccount(secrets: try lifted { () throws(KeyValidationError) in try OlmAccountSecrets.generate() }, deviceKeys: [1]),
                in: &txn)
        }
        var left = count
        while left > 0 {
            let size = min(left, 50)
            let keys = try (0..<size).map { _ in try Curve25519PrivateKey.generate() }
            try await CryptoStore.write(writer) { txn throws(StoreFailure) in
                let ids = try OlmAccountStore.reserveKeyIds(try lifted { () throws(PreKeyIdError) in try KeyIdCount(Int64(size)) }, in: &txn).ids
                let batch = IntentID.random()
                _ = try PreKeyStore.insert(
                    zip(ids, keys).map { NewPreKey(id: $0.0, kind: .oneTime, privateKey: $0.1, signedJSON: [1]) }, batch: batch, in: &txn)
                try PreKeyStore.markPublished(batch: batch, now: ServerInstant(milliseconds: 1_700_000_000_000), in: &txn)
            }
            left -= size
        }
    }
}
