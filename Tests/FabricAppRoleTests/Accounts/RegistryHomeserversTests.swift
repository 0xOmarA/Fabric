import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Where an account's requests go is read from the registry (`RegistryHomeservers`). A registry that cannot be read
/// says nothing about the account: it answers `unreadable`, which makes the request wait, and only a registry that reads
/// and holds no row for the account answers `notRegistered`, which ends the request as not signed in and the sync
/// loop's session with it. Collapsing the two ended a signed-in account's session whenever a read failed for a moment.
@Suite(.scratchDirectory)
struct RegistryHomeserversTests {
    /// An account the registry does not hold is not registered while the registry reads, and unreadable, not
    /// unregistered, while its account table cannot be read.
    @Test func unreadableRegistryIsNotTakenForAnAccountThatIsGone() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "homeservers"))
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let endpoints = RegistryHomeservers(registry: registry)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")

        // Act
        let readable = await endpoints.homeserver(of: account)
        try UnreadableRegistry.make(under: paths)
        let unreadable = await endpoints.homeserver(of: account)
        try UnreadableRegistry.restore(under: paths)
        let restored = await endpoints.homeserver(of: account)

        // Assert
        #expect(readable == .notRegistered)
        #expect(unreadable == .unreadable)
        #expect(restored == .notRegistered)
    }
}
