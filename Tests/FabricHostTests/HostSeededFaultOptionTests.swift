import FabricAgentAccess
import FabricAgentAccessFixtures
@testable import FabricHostKit
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `--seeded-fault <name>` (agent access 17.5): a test host seeds a fault the generic tests are shown to catch into the
/// fixture catalog it serves, and only there.
@Suite(.scratchDirectory)
struct HostSeededFaultOptionTests {
    /// The options of a test host on a scratch root with `extra`, or why they were refused.
    private static func options(_ extra: [String]) throws -> Result<HostOptions, HostOptionError> {
        let root = try TestScratch.newFolder(named: "seeded").path(percentEncoded: false)
        do {
            return .success(try HostOptions.parse(["--host-role", "agent", "--root", root] + extra))
        } catch {
            return .failure(error)
        }
    }

    /// Each fault's name parses to it under `--agent-access fixtures`, and its entries hold `fixture_whoami` once, in
    /// the fixture catalog's place, as the faulted tool; no option is no fault; an unknown name, or a fault without the
    /// fixture catalog, is refused.
    @Test func seededFaultNeedsTheFixtureCatalogAndAKnownName() throws {
        // Arrange
        let fixtures = ["--agent-access", "fixtures", "--access-port", "any"]

        // Act
        let seeded = try Self.options(fixtures + ["--seeded-fault", "untrusted-text-in-error"]).get()
        let plain = try Self.options(fixtures).get()
        let unknown = try Self.options(fixtures + ["--seeded-fault", "no-such-fault"])
        let production = try Self.options(["--agent-access", "on", "--access-port", "any", "--seeded-fault", "untrusted-text-in-error"])
        let names = try AccessCatalog(entries: SeededFault.untrustedTextInError.entries).descriptors.map(\.name.rawValue)
        let served = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries).descriptors.map(\.name.rawValue)

        // Assert
        #expect(seeded.seededFault == .untrustedTextInError)
        #expect(plain.seededFault == nil)
        #expect(unknown.map(\.seededFault) == .failure(.malformed("--seeded-fault", "no-such-fault")))
        #expect(production.map(\.seededFault) == .failure(.malformed("--seeded-fault", "needs --agent-access fixtures")))
        #expect(names == served)
    }
}
