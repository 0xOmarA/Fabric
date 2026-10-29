import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The logout journal also ends the account's identity server tokens (EI 1.11, 1.37): read while the store exists,
/// kept in the pending-logout item, and logged out best effort after the homeserver session, never deciding the step.
@Suite(.scratchDirectory)
struct IdentityLogoutJournalTests {
    /// Signing out with an identity token in the store sends `POST /_matrix/identity/v2/account/logout` to that identity
    /// server with that token in its own scope after the homeserver's `POST /logout`; an identity server that fails the
    /// logout leaves the journal's outcome as the homeserver's.
    @Test func signingOutLogsOutOfTheIdentityServer() async throws {
        // Arrange
        let open = try await JournalFixture.writing()
        let fixture = open.fixture
        let server = try IdentityServerURL(validating: "https://id.example.org")
        let other = try IdentityServerURL(validating: "https://down.example.org")
        let writer = open.writer
        _ = try await writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
            try IdentitySessionRecord.store(IdentityAccessToken("identity-token"), for: server, in: &txn)
            try IdentitySessionRecord.store(IdentityAccessToken("other-token"), for: other, in: &txn)
        }
        await writer.release()
        fixture.sender.script(.identityLogout, .failure(.connectivity(.refused)))
        fixture.sender.script(.identityLogout, .value(JSONObject()))

        // Act
        _ = try await fixture.journal().beginLogout(fixture.account, consent: fixture.consent)
        let finished = await fixture.journal().resume(fixture.account)

        // Assert
        let operations = fixture.sender.requests.map(\.operation)
        let identity = fixture.sender.requests(.identityLogout)
        #expect(finished == .completed(.sessionEnded))
        #expect(operations.firstIndex(of: .logout).map { index in operations.lastIndex(of: .identityLogout).map { index < $0 } ?? false } == true)
        #expect(
            identity.map(\.scope) == [
                .identityServer(IdentityServerScope(requester: .logoutJournal, server: other, credential: .token(IdentityAccessToken("other-token")))),
                .identityServer(IdentityServerScope(requester: .logoutJournal, server: server, credential: .token(IdentityAccessToken("identity-token")))),
            ])
        #expect(identity.map(\.target) == Array(repeating: "/_matrix/identity/v2/account/logout", count: 2))
    }

    /// The pending-logout item keeps the identity tokens through the wipe and reads them back; an item of an earlier build
    /// without them reads with none, and an entry that does not read is left out rather than sent.
    @Test func pendingLogoutItemCarriesTheIdentityTokens() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let maintainer = fixture.custody.custodian.maintainer
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let target = IdentityLogoutTarget(server: try IdentityServerURL(validating: "https://id.example.org"), token: IdentityAccessToken("t"))
        let record = PendingLogoutRecord(homeserver: homeserver, session: .legacy(AccessToken("a")), identity: [target])
        let earlier = "{\"v\":1,\"homeserver\":\"https://example.org\",\"api\":\"legacy\",\"access\":\"a\"}"
        let damaged =
            "{\"v\":1,\"homeserver\":\"https://example.org\",\"api\":\"legacy\",\"access\":\"a\",\"identity\":[{\"server\":\"http://id.example.org\",\"token\":\"t\"},{\"token\":\"u\"}]}"

        // Act
        try await maintainer.savePendingLogout(record, for: fixture.account)
        let roundTrip = await maintainer.readPendingLogout(for: fixture.account)
        fixture.keychain.overwrite(fixture.pendingItem, with: Array(earlier.utf8))
        let fromEarlier = await maintainer.readPendingLogout(for: fixture.account)
        fixture.keychain.overwrite(fixture.pendingItem, with: Array(damaged.utf8))
        let fromDamaged = await maintainer.readPendingLogout(for: fixture.account)

        // Assert
        #expect(roundTrip == .present(record))
        #expect(fromEarlier == .present(PendingLogoutRecord(homeserver: homeserver, session: .legacy(AccessToken("a")))))
        #expect(fromDamaged == .present(PendingLogoutRecord(homeserver: homeserver, session: .legacy(AccessToken("a")))))
    }
}
