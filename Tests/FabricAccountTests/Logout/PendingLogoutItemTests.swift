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

    /// A wipe killed after the account's cache directory left its place for its tombstone, and before the tombstone's
    /// deletion, is finished by the repeat: the tombstone goes, and a cache directory the owner made again before the
    /// wipe started is moved away and deleted the same way, so neither the directory nor a tombstone stays behind.
    @Test func theRepeatOfAWipeKilledAfterTheCacheDirectoryLeftItsPlaceDeletesItsTombstone() async throws {
        // Arrange
        let fixture = try await CustodyFixture.make()
        let wipe = LocalWipe(paths: fixture.paths)
        let consent = DestructiveConsent(confirming: .account(fixture.account))
        let cacheDirectory = fixture.paths.account(fixture.account).cacheDirectory
        let cacheTombstone = fixture.paths.cacheTombstone(of: fixture.account)
        try FileManager.default.createDirectory(at: cacheTombstone.appending(path: "media"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDirectory.appending(path: "media"), withIntermediateDirectories: true)
        try wipe.retireDirectory(of: fixture.account, consent: consent)
        let presentFirst = FileManager.default.fileExists(atPath: cacheDirectory.path(percentEncoded: false))

        // Act
        try wipe.removeRemains(of: fixture.account, consent: consent)
        let afterFirst = [cacheDirectory, cacheTombstone].map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        try FileManager.default.createDirectory(at: cacheTombstone, withIntermediateDirectories: false)
        try wipe.removeRemains(of: fixture.account, consent: consent)
        let afterRepeat = [cacheDirectory, cacheTombstone].map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }

        // Assert
        #expect(presentFirst)
        #expect(afterFirst == [false, false])
        #expect(afterRepeat == [false, false])
        #expect(cacheTombstone.deletingLastPathComponent() == cacheDirectory.deletingLastPathComponent())
    }
}

/// The pending-logout item's layout and refusals (EI 1.6, 1.11) through the custodian's maintainer, over a
/// `KeychainFixture`: only the Keychain is involved, so no store exists, and the custodian's deadlines never pass.
@Suite
struct PendingLogoutItemLayoutTests {
    /// A legacy and an OAuth session survive the item: written by `savePendingLogout`, read back equal, in the
    /// documented layout (version 1, the homeserver, the API and the tokens), and gone after the deletion, which also
    /// succeeds when nothing is left.
    @Test func legacyAndOAuthSessionsRoundTripThroughThePendingLogoutItemInTheDocumentedLayout() async throws {
        // Arrange
        let fixture = try KeychainFixture.make()
        let maintainer = fixture.custodian.maintainer
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let session = OAuthSession(
            issuer: "https://example.org/", clientId: "client", tokenEndpoint: try EndpointURL("https://example.org/token"),
            revocationEndpoint: try EndpointURL("https://example.org/revoke"))
        let legacy = PendingLogoutRecord(homeserver: homeserver, session: .legacy(AccessToken("legacy-token")))
        let oauth = PendingLogoutRecord(
            homeserver: homeserver,
            session: .oauth(OAuthEnding(session: session, access: AccessToken("access"), refresh: .issued(RefreshToken("refresh")))))
        let consent = DestructiveConsent(confirming: .account(fixture.account))

        // Act
        try await maintainer.savePendingLogout(legacy, for: fixture.account)
        let readLegacy = await maintainer.readPendingLogout(for: fixture.account)
        let legacyBytes = fixture.keychain.value(of: fixture.pendingLogoutItem) ?? []
        try await maintainer.savePendingLogout(oauth, for: fixture.account)
        let readOAuth = await maintainer.readPendingLogout(for: fixture.account)
        try await maintainer.deletePendingLogout(for: fixture.account, consent: consent)
        let afterDeletion = await maintainer.readPendingLogout(for: fixture.account)
        let itemAfterDeletion = fixture.keychain.value(of: fixture.pendingLogoutItem)
        try await maintainer.deletePendingLogout(for: fixture.account, consent: consent)

        // Assert
        #expect(readLegacy == .present(legacy))
        #expect(readOAuth == .present(oauth))
        #expect(afterDeletion == .absent)
        #expect(itemAfterDeletion == nil)
        let layout = try JSONDocument.parse(legacyBytes).root
        #expect(try layout.decode(Int64.self, at: "v") == 1)
        #expect(try layout.decode(String.self, at: "api") == "legacy")
        #expect(try layout.decode(String.self, at: "access") == "legacy-token")
        #expect(try layout.decode(String.self, at: "homeserver") == homeserver.baseText)
    }

    /// A legacy session's refresh token is kept in the item (`refresh`), so an access token that expires before the
    /// logout goes out can be renewed; an item an earlier build wrote, without `refresh`, still reads as the session
    /// with nothing to renew it.
    @Test func aLegacySessionsRefreshTokenIsKeptAndAnItemWithoutOneStillReads() async throws {
        // Arrange
        let fixture = try KeychainFixture.make()
        let maintainer = fixture.custodian.maintainer
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let refreshable = PendingLogoutRecord(
            homeserver: homeserver, session: .legacy(AccessToken("legacy-token"), refresh: .issued(RefreshToken("legacy-refresh"))))
        let earlier: JSONValue = ["v": 1, "homeserver": "https://example.org", "api": "legacy", "access": "legacy-token"]

        // Act
        try await maintainer.savePendingLogout(refreshable, for: fixture.account)
        let read = await maintainer.readPendingLogout(for: fixture.account)
        let bytes = fixture.keychain.value(of: fixture.pendingLogoutItem) ?? []
        fixture.keychain.overwrite(fixture.pendingLogoutItem, with: earlier.encoded())
        let readEarlier = await maintainer.readPendingLogout(for: fixture.account)

        // Assert
        #expect(read == .present(refreshable))
        #expect(try JSONDocument.parse(bytes).root.decode(String.self, at: "refresh") == "legacy-refresh")
        #expect(readEarlier == .present(PendingLogoutRecord(homeserver: homeserver, session: .legacy(AccessToken("legacy-token")))))
    }

    /// An item of another layout version is `malformed` and never read as a session; a deletion whose consent names
    /// another account is refused and leaves the item's bytes exactly as they were.
    @Test func anItemOfANewerLayoutReadsMalformedAndAConsentForAnotherAccountDeletesNothing() async throws {
        // Arrange
        let fixture = try KeychainFixture.make()
        let newerLayout: JSONValue = ["v": 2, "homeserver": "https://example.org", "api": "legacy", "access": "t"]
        fixture.keychain.overwrite(fixture.pendingLogoutItem, with: newerLayout.encoded())
        let other = try AccountKey("ffffffffffffffffffffffffffffffff")

        // Act
        let read = await fixture.custodian.maintainer.readPendingLogout(for: fixture.account)
        let refusal = await #expect(throws: LogoutItemFailure.self) {
            try await fixture.custodian.maintainer.deletePendingLogout(
                for: fixture.account, consent: DestructiveConsent(confirming: .account(other)))
        }

        // Assert
        #expect(read == .malformed)
        #expect(refusal == .consentForAnotherSubject)
        #expect(fixture.keychain.value(of: fixture.pendingLogoutItem) == newerLayout.encoded())
        #expect(fixture.keychain.counts.deletes == 0)
    }
}
