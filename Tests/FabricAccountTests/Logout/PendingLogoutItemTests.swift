import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import Foundation
import Testing

/// The pending-logout item (EI 1.6, 1.11) and the wipe's file deletions.
@Suite(.scratchDirectory)
struct PendingLogoutItemTests {
    /// A legacy and an OAuth session survive the item: written by `savingServerLogout`, read back equal by
    /// `serverLogout`, in the documented layout (version 1, the homeserver, the API and the tokens), and gone after
    /// the deletion, which also succeeds when nothing is left.
    @Test func pendingLogoutItemRoundTripsLegacyAndOAuthSessions() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let maintainer = fixture.custodian.maintainer
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let session = OAuthSession(
            issuer: "https://example.org/", clientId: "client", tokenEndpoint: try EndpointURL("https://example.org/token"),
            revocationEndpoint: try EndpointURL("https://example.org/revoke"))
        let legacy = PendingLogoutRecord(homeserver: homeserver, session: .legacy(AccessToken("legacy-token")))
        let oauth = PendingLogoutRecord(
            homeserver: homeserver,
            session: .oauth(OAuthEnding(session: session, access: AccessToken("access"), refresh: .issued(RefreshToken("refresh")))))
        let item = KeychainNamespace.testRun("unit").pendingLogoutItem(fixture.account)
        let consent = DestructiveConsent(confirming: .account(fixture.account))

        // Act
        try await maintainer.savePendingLogout(legacy, for: fixture.account)
        let readLegacy = await maintainer.readPendingLogout(for: fixture.account)
        let legacyBytes = fixture.keychain.value(of: item) ?? []
        try await maintainer.savePendingLogout(oauth, for: fixture.account)
        let readOAuth = await maintainer.readPendingLogout(for: fixture.account)
        try await maintainer.deletePendingLogout(for: fixture.account, consent: consent)
        let afterDeletion = await maintainer.readPendingLogout(for: fixture.account)
        try await maintainer.deletePendingLogout(for: fixture.account, consent: consent)

        // Assert
        #expect(readLegacy == .present(legacy))
        #expect(readOAuth == .present(oauth))
        #expect(afterDeletion == .absent)
        let layout = try JSONDocument.parse(legacyBytes).root
        #expect(try layout.decode(Int64.self, at: "v") == 1)
        #expect(try layout.decode(String.self, at: "api") == "legacy")
        #expect(try layout.decode(String.self, at: "access") == "legacy-token")
        #expect(try layout.decode(String.self, at: "homeserver") == homeserver.baseText)
    }

    /// An item of another layout version is `malformed` and never sent; a deletion whose consent names another
    /// account is refused and leaves it.
    @Test func itemOfUnknownLayoutReadsMalformedAndForeignConsentIsRefused() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let item = KeychainNamespace.testRun("unit").pendingLogoutItem(fixture.account)
        let newerLayout: JSONValue = ["v": 2, "homeserver": "https://example.org", "api": "legacy", "access": "t"]
        fixture.keychain.overwrite(item, with: newerLayout.encoded())
        let other = try AccountKey("ffffffffffffffffffffffffffffffff")

        // Act
        let read = await fixture.custodian.maintainer.readPendingLogout(for: fixture.account)
        let refusal = await #expect(throws: LogoutItemFailure.self) {
            try await fixture.custodian.maintainer.deletePendingLogout(for: fixture.account, consent: DestructiveConsent(confirming: .account(other)))
        }

        // Assert
        #expect(read == .malformed)
        #expect(refusal == .consentForAnotherSubject)
        #expect(fixture.keychain.value(of: item) != nil)
    }

    /// The account directory leaves its place in one rename and, with the caches, is deleted; a repeat after a
    /// kill does nothing more, and a consent for another account deletes nothing.
    @Test func localWipeRetiresTheDirectoryAndToleratesRepeats() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let wipe = LocalWipe(paths: fixture.paths)
        let consent = DestructiveConsent(confirming: .account(fixture.account))
        let caches = fixture.paths.account(fixture.account).mediaCache
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        let refusal = #expect(throws: LocalWipeFailure.self) {
            try wipe.retireDirectory(of: fixture.account, consent: DestructiveConsent(confirming: .mediaCache))
        }

        // Act
        try wipe.retireDirectory(of: fixture.account, consent: consent)
        let tombstoned = FileManager.default.fileExists(atPath: wipe.tombstone(of: fixture.account).appending(path: "store.sqlite").path(percentEncoded: false))
        try wipe.removeRemains(of: fixture.account, consent: consent)
        try wipe.retireDirectory(of: fixture.account, consent: consent)
        try wipe.removeRemains(of: fixture.account, consent: consent)

        // Assert
        #expect(refusal == .consentForAnotherSubject)
        #expect(tombstoned)
        #expect(!wipe.directoryPresent(of: fixture.account))
        #expect(!FileManager.default.fileExists(atPath: wipe.tombstone(of: fixture.account).path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: caches.deletingLastPathComponent().path(percentEncoded: false)))
    }
}
