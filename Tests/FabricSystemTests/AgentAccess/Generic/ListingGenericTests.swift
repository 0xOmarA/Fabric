import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G1 `listingMatchesTheCatalog` (agent access 17.5) over the catalog the fixture host serves, production's tools and
/// every fixture's: for an approved client of each scope, in each era, `tools/list` names exactly the catalog's tools
/// that scope admits (alice's full account holds every account gate the catalog declares, and room gates count as
/// holding when listing, 5.6), in catalog order, and a second connection of the same client lists the same.
@Suite(.scratchDirectory, .serialized)
struct ListingGenericTests {
    /// The listing of each era and scope equals the catalog's tools of that scope, in catalog order, on two
    /// connections.
    @Test(arguments: [MCPClientEra.modern, .legacy], [GrantScope.read, .readAndSend])
    func listingMatchesTheCatalog(era: MCPClientEra, scope: GrantScope) async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
            let expected = catalog.descriptors.filter { $0.baseScope <= scope.accessScope }.map(\.name.rawValue)
            let client = try await kit.client(scope, era: era)

            // Act
            let first = try await client.listTools()
            try await client.disconnect()
            await client.stop()
            let again = try await kit.connect(as: kit.lastApprovedIdentity, era: era)
            let second = try await again.listTools()
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(first == expected)
            #expect(second == first)
        }
    }
}

extension GrantScope {
    /// The catalog's scope of the same name.
    var accessScope: AccessScope {
        switch self {
        case .read: .read
        case .readAndSend: .readAndSend
        }
    }
}
