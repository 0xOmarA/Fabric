import FabricAppRole
import FabricE2EE
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// The design corpus's key sharing (DESIGN.md 5.2): the corpus's people are nio peers that never cross-sign their
/// devices, and Fabric's account default (`crossSignedOnly`, owner decision 15) withholds room keys from such devices,
/// so the scene's account chooses the policy that shares with them before the corpus's first row.
/// `designCorpusSeedsEveryListedState` is the end-to-end proof: every Fabric message of the corpus is recorded only
/// once a nio peer decrypted it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CorpusKeySharingTests {
    /// Seeding the corpus stores the account's choice `crossSignedOrIdentityless` before any row runs, so it is in the
    /// store after seeding no row at all, and under it a device like the nio peers' (its owner publishes no
    /// cross-signing identity and did not cross-sign it) receives room keys.
    @Test(.reservedServerSlots(1))
    func seedingChoosesTheKeySharingPolicyOfPeersThatNeverCrossSign() async throws {
        // Arrange
        let nioDevice = DeviceStanding(identity: .noIdentity, crossSigning: .notCrossSigned)

        // Act
        let run = try await DesignScene.run { scene in
            _ = try await scene.signIn()
            _ = try await scene.seedCorpus([])
            let session = try #require(scene.shownSession())
            return try await session.surface.readers.read { snapshot throws(StoreFailure) in try SharingPolicyStore.account(in: snapshot) }.value
        }

        // Assert
        #expect(run.value == .chosen(.crossSignedOrIdentityless))
        #expect(run.value.effective.evaluate(nioDevice) == .share)
    }
}
