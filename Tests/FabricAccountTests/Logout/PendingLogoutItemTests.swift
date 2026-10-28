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
}
