import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// `identity_session` of the `account` module (EI 1.37): per identity server, a sealed token and the clear-text lookup
/// consent; and the step that brings a version 2 store to it.
@Suite(.scratchDirectory)
struct IdentitySessionRecordTests {
    /// Tokens are kept per server and sealed (the stored bytes do not hold the token text), a later token replaces an
    /// earlier one, the tokens of other servers are listed for logout, forgetting clears only the token, and the
    /// consent starts not given and stays given.
    @Test func identityTokensAreSealedPerServerAndForgottenAlone() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        let one = try IdentityServerURL(validating: "https://one.example.org")
        let two = try IdentityServerURL(validating: "https://two.example.org")
        let time = ManualTimeSource()
        func write(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
            let now = time.timeSource.continuousNow
            _ = try await unit.writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body)
        }

        // Act
        try await write { txn throws(StoreFailure) in
            try IdentitySessionRecord.store(IdentityAccessToken("first-one"), for: one, in: &txn)
            try IdentitySessionRecord.store(IdentityAccessToken("second-one"), for: one, in: &txn)
            try IdentitySessionRecord.store(IdentityAccessToken("token-two"), for: two, in: &txn)
            try IdentitySessionRecord.recordUnhashedConsent(for: two, in: &txn)
        }
        let others = try await unit.readers.read { snapshot throws(StoreFailure) in try IdentitySessionRecord.tokens(otherThan: one, in: snapshot) }.value
        let raw = try await unit.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(SealedTokenBytes.ofServer, "https://one.example.org").first ?? []
        }.value
        try await write { txn throws(StoreFailure) in try IdentitySessionRecord.forget(two, in: &txn) }
        let afterForget = try await unit.token(at: "https://two.example.org")
        let consents = try await unit.readers.read { snapshot throws(StoreFailure) in
            [try IdentitySessionRecord.unhashedConsent(for: one, in: snapshot), try IdentitySessionRecord.unhashedConsent(for: two, in: snapshot)]
        }.value

        // Assert
        #expect(try await unit.token(at: "https://one.example.org") == .token(IdentityAccessToken("second-one")))
        #expect(others == [HeldIdentityToken(serverText: "https://two.example.org", token: IdentityAccessToken("token-two"))])
        #expect(!raw.isEmpty)
        #expect(raw.firstRange(of: Array("second-one".utf8)) == nil)
        #expect(afterForget == .none)
        #expect(consents == [.notGiven, .given])
    }

    /// The `account-v2.sqlite` fixture, migrated by the owner, records the module at this build's version with an empty
    /// `identity_session`, so its first identity feature registers; its credentials still read.
    @Test func accountVersionTwoStoreMigratesToAnEmptyIdentitySession() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(AccountModule.id, .second)
        let time = ManualTimeSource()
        let now = time.timeSource.continuousNow

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(
            store.modules, trace: TraceID.random(), context: CommitContext(attention: .none, now: now, receivedAt: now))
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'account'", on: store.store.paths.store)
        let rows = try RawFile.integer("SELECT count(*) FROM identity_session", on: store.store.paths.store)
        let credentials = try RawFile.integer("SELECT count(*) FROM credentials", on: store.store.paths.store)

        // Assert
        #expect(version == AccountModule.currentVersion.value)
        #expect(version == 3)
        #expect(rows == 0)
        #expect(credentials == 1)
    }
}

/// The stored, still sealed, token bytes of one server.
private enum SealedTokenBytes: StoreQuery {
    /// By server text.
    case ofServer

    /// The server text.
    typealias Bindings = String
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT token FROM identity_session WHERE server = ?1" }
    /// `account`.
    var module: SchemaModuleID { .account }
}
