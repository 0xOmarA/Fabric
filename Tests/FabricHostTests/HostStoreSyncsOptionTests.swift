import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `--store-syncs declared|skipped` (backbone 2.4): without it a host's stores make the syncs their files declare, as
/// the bundled roles' always do; `skipped` opens them with the test host's skipping profile, through its runtime role,
/// whichever role the host behaves as; any other value is refused.
@Suite(.scratchDirectory)
struct HostStoreSyncsOptionTests {
    /// The syncs of a host of `role` with `extra`, or why the host refuses them.
    private static func syncs(_ extra: [String], role: String) throws -> Result<StoreSyncs, HostOptionError> {
        let root = try TestScratch.newFolder(named: "syncs").path(percentEncoded: false)
        do {
            return .success(try HostOptions.parse(["--host-role", role, "--root", root] + extra).storeSyncs)
        } catch {
            return .failure(error)
        }
    }

    /// No option, `declared` and `skipped` on both roles; the runtime role of a skipping host opens its stores with
    /// the skipping profile in the sizes of the role it behaves as.
    @Test func storeSyncsAreDeclaredUnlessTheRigSkipsThem() throws {
        // Arrange
        let roles = ["app", "agent"]

        // Act
        let none = try roles.map { try Self.syncs([], role: $0) }
        let declared = try roles.map { try Self.syncs(["--store-syncs", "declared"], role: $0) }
        let skipped = try roles.map { try Self.syncs(["--store-syncs", "skipped"], role: $0) }
        let other = try Self.syncs(["--store-syncs", "never"], role: "app")

        // Assert
        #expect(none == [.success(.declared), .success(.declared)])
        #expect(declared == [.success(.declared), .success(.declared)])
        #expect(skipped == [.success(.skippedByTheTestHost), .success(.skippedByTheTestHost)])
        #expect(other == .failure(.malformed("--store-syncs", "never")))
        #expect(RuntimeRole.host(.app, syncs: .skippedByTheTestHost).connectionProfile == ConnectionProfile.host.making(.skippedByTheTestHost))
        #expect(RuntimeRole.host(.agent, syncs: .skippedByTheTestHost).connectionProfile == ConnectionProfile.agent.making(.skippedByTheTestHost))
        #expect([RuntimeRole.app, .agent].map(\.connectionProfile.syncs) == [.declared, .declared])
    }
}
