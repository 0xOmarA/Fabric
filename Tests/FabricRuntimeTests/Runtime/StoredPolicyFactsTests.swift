import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The account-management policy reads exactly what production stores (ES 1.2.5, EI 1.34): a `server_facts` document
/// written through `ServerFactsRecord` and read back through `StoredPolicyFacts` over the account's readers decides the
/// account actions, and a store that never recorded facts answers unknown instead of a guess.
@Suite(.scratchDirectory)
struct StoredPolicyFactsTests {
    /// A document of a v1.15 server with `m.change_password: false`, `m.profile_fields` allowing only `displayname`, a
    /// lock-only `m.account_moderation` and a confirmed absent `/auth_metadata`, written as `ServerFactsLoop` writes it:
    /// the policy read from the store withholds the password change, manages the avatar, offers no removal, grants the
    /// lock only and keeps deactivation native.
    @Test func policyBuiltFromTheStoredDocumentFollowsItsFacts() async throws {
        // Arrange
        let store = try await PolicyStore.make()
        let capabilities = ServerCapabilities(
            changePassword: BooleanCapability(enabled: false), profileFields: ProfileFieldsCapability(enabled: true, allowed: ["displayname"]),
            accountModeration: AccountModerationCapability(lock: true))
        try await store.record(
            ServerFacts(
                versions: .known(SupportedVersions(versions: ["v1.15"])), capabilities: .known(capabilities), mediaConfig: .unknown(.notYetLoaded),
                authMetadata: .confirmedAbsent, refreshedAt: try CommitSeq(1)))

        // Act
        let policy = await StoredPolicyFacts(readers: store.readers).storedPolicy()
        await store.release()

        // Assert
        #expect(policy.passwordChange == .unavailable(.capability(.changePassword)))
        #expect(policy.profileField("displayname") == .editable(.notOffered))
        #expect(policy.profileField("avatar_url") == .managedByServer(.capability(.profileFields)))
        #expect(policy.moderation(.lock) == .native)
        #expect(policy.moderation(.suspend) == .unavailable(.capability(.accountModeration)))
        #expect(policy.deactivation == .native)
        #expect(policy.unansweredFacts.isEmpty)
    }

    /// A store no refresh wrote answers every action unknown, so the operations read the server before sending.
    @Test func storeWithoutFactsAnswersUnknown() async throws {
        // Arrange
        let store = try await PolicyStore.make()

        // Act
        let policy = await StoredPolicyFacts(readers: store.readers).storedPolicy()
        await store.release()

        // Assert
        #expect(policy == .unknown)
        #expect(policy.passwordChange == .unknown)
    }
}

/// An account store with the production modules, its writer and readers.
struct PolicyStore {
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool

    /// A fresh store.
    static func make() async throws -> PolicyStore {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "policy")), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = FixtureSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed())
        return PolicyStore(writer: writer, readers: try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys))
    }

    /// Writes `facts` as the server facts loop does.
    func record(_ facts: ServerFacts) async throws {
        let context = CommitContext(attention: .none, now: ContinuousClock.now, receivedAt: ContinuousClock.now)
        _ = try await writer.write(.job(ServerFactsLoop.job, TraceID.random()), context: context) { txn throws(StoreFailure) in
            try ServerFactsRecord.record(facts, in: &txn)
        }
    }

    /// Releases the writer.
    func release() async {
        await writer.release()
    }
}
