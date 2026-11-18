import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The security overview's key storage comes from the configuration verdict (EI 1.26: "the UI's key storage state and
/// every repair action come from this verdict"; the A51 repair R062): a default-key pointer whose key holds none of the
/// secrets is configured secret storage that needs a repair, never recovery set up.
@MainActor
@Suite(.scratchDirectory)
struct SecurityKeyStorageTests {
    /// The pointer names a described key, but no cross-signing key is stored under it (another client set secret storage
    /// up without them): the overview's verdict is `crossSigningMissingFromSecretStorage`, whose repair stores the held
    /// keys, and recovery does not read as fully set up.
    @Test func aDefaultKeyWithoutTheSecretsIsNotRecoverySetUp() async throws {
        // Arrange
        let scene = try await KeyStorageScene.make()

        // Act
        let overview = try await scene.overview(after: [])

        // Assert
        #expect(overview?.recovery == .loaded(.configured))
        #expect(overview?.keyStorage == .crossSigningMissingFromSecretStorage)
        #expect(overview?.keyStorage.repair == .storeHeldSecrets)
        #expect(overview?.isRecoveryFullySetUp == false)
        await scene.store.release()
    }

    /// The same pointer with every cross-signing key stored under the default key and nothing else wrong: the verdict is
    /// `consistent` and recovery reads as fully set up.
    @Test func aDefaultKeyHoldingTheSecretsIsRecoverySetUp() async throws {
        // Arrange
        let scene = try await KeyStorageScene.make()
        let entry = #"{"encrypted":{"k1":{"iv":"aaaaaaaaaaaaaaaaaaaaaa==","ciphertext":"YWJj","mac":"bWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWE="}}}"#
        let secrets = ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"].map { ($0, entry) }

        // Act
        let overview = try await scene.overview(after: secrets)

        // Assert
        #expect(overview?.keyStorage == .consistent)
        #expect(overview?.isRecoveryFullySetUp == true)
        await scene.store.release()
    }
}

/// A presentation store whose stream is streaming, whose own device list was queried, and whose account data points at a
/// described default key `k1`, with the security overview over it.
@MainActor
struct KeyStorageScene {
    /// The store.
    let store: PresentationStore
    /// The frames the model's query runs on.
    let frames: TestFrames
    /// The model.
    let security: SecurityModel

    /// The scene before the account data is written.
    static func make() async throws -> KeyStorageScene {
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        let security = SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames, time: ManualTimeSource().timeSource)
        await frames.run { security.statistics.applications == 1 }
        return KeyStorageScene(store: store, frames: frames, security: security)
    }

    /// The overview once the stream streams, the own list is queried, the pointer and `k1`'s description are stored, and
    /// so is every document of `documents` (type and content).
    func overview(after documents: [(String, String)]) async throws -> SecurityOverview? {
        let me = PresentationStore.me
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(SecurityPositionWrite.streaming, NoBindings(), effect: .bookkeeping)
            let nid = try txn.intern(me)
            _ = try TrackedUserStore.track(me, nid: nid, in: &txn)
            guard case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the own user is not tracked"))
            }
            _ = try TrackedUserStore.recordQueried(
                PendingQuery(nid: nid, user: me, generation: record.generation), validation: .at(ServerInstant(milliseconds: 1_700_000_000_000)),
                in: &txn)
            let pointer = [("m.secret_storage.default_key", #"{"key":"k1"}"#), ("m.secret_storage.key.k1", #"{"algorithm":"m.secret_storage.v1.aes-hmac-sha2"}"#)]
            for (type, content) in pointer + documents {
                try txn.execute(SecurityAccountDataWrite.global, Parameters(type, Array(content.utf8)), effect: .changes([.accountData: [.account]]))
            }
        }
        await frames.run { security.statistics.applications == 2 }
        return security.overview
    }
}
