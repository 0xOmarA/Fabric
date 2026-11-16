import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricWork
import Foundation
import Testing

/// EI 1.28 step 3 against reads that lag behind the identity upload (B-6, C67): the sender answers `/keys/query` after
/// `device_signing/upload` with the answer the server gave before it, as a worker or cache that has not caught up does.
/// The upload was accepted, so the private keys it was made from are never dropped on such a read.
extension IdentityOperationTests {
    /// Two reads after the upload still show no identity: the check reads again after its pauses, the third read shows
    /// the generated master, and the bootstrap succeeds holding the private keys of the identity the server publishes.
    @Test
    func readsThatHaveNotCaughtUpAreReadAgainAndTheBootstrapSucceeds() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            sender.after(RequestMatch(.uploadCrossSigningKeys)) { sender.answerWithEarlier(.queryKeys, times: 2) }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(outcome == .succeeded)
            #expect(try await scenario.device.status(run.id) == .ended(.succeeded))
            #expect(Self.ownKeyReadsAfterUpload(sender) >= 3)
            #expect(held != nil)
            #expect(held == published)
        }
    }

    /// Every read the check makes shows no identity: after its last read the operation ends `publicationUnconfirmed`,
    /// having read exactly `PublicationReads.limit` times, and the private keys of the identity the server publishes are
    /// held, so nothing generated is lost.
    @Test
    func readsThatNeverCatchUpEndUnconfirmedAndKeepTheKeys() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            sender.after(RequestMatch(.uploadCrossSigningKeys)) { sender.answerWithEarlier(.queryKeys, times: 1_000) }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let published = try await scenario.checker.check(keys: []).master
            let held = try await Self.heldMaster(scenario)

            // Assert
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.publicationUnconfirmed))
            #expect(Self.ownKeyReadsAfterUpload(sender) >= 8)
            #expect(published != nil)
            #expect(held == published)
        }
    }

    /// Another device publishes its own identity right after ours: the reads show that other master, so the operation ends
    /// `resetSuperseded` as before, and holds no key of the identity that lost.
    @Test
    func anotherIdentityOnTwoReadsEndsSuperseded() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let sender = scenario.device.sender
            let other = Recorded<DriverReset>()
            sender.after(RequestMatch(.uploadCrossSigningKeys)) {
                other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "merge"])))
            }

            // Act
            let run = try await scenario.device.perform(try PreparedIdentityOperation.bootstrapCrossSigning())
            let outcome = try await scenario.settled(run)
            let held = try await Self.heldMaster(scenario)

            // Assert
            let reset = try #require(other.first)
            #expect(outcome == .failed(.preconditionFailed))
            #expect(try await scenario.device.status(run.id) == .ended(.resetSuperseded))
            #expect(held == nil)
            #expect(!reset.master.isEmpty)
        }
    }

    /// The master public key whose private half this Mac holds, unpadded Base64.
    private static func heldMaster(_ scenario: IdentityScenario) async throws -> String? {
        try await scenario.device.store.read { txn throws(StoreFailure) -> String? in
            guard case .found(let key) = try PrivateKeyStore.key(.master, in: txn) else {
                return nil
            }
            return Base64.encode(key.publicKey)
        }
    }

    /// The `/keys/query` requests sent after the identity upload, answered or served stale.
    private static func ownKeyReadsAfterUpload(_ sender: InterleavingSender) -> Int {
        let requests = sender.requests
        guard let upload = requests.firstIndex(where: { $0.operation == .uploadCrossSigningKeys }) else {
            return 0
        }
        return requests[(upload + 1)...].filter { $0.operation == .queryKeys }.count
    }
}
