import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G1 `listingMatchesTheCatalog` (agent access 17.5) over the catalog the fixture host serves, production's tools and
/// every fixture's: for an approved client of each scope, in each era, `tools/list` over every page names exactly the
/// catalog's tools that scope admits (alice's full account holds every account gate the catalog declares, and room
/// gates count as holding when listing, 5.6), in catalog order; each tool carries the annotations its effect derives
/// (5.7), never hand-written ones; every name passes the SDK's own `validate_tool_name`; and a second connection of the
/// same client receives the listing byte for byte. The fixture host pages its listings at 8 (7.1), so a listing of more
/// tools spans pages and the SDK's own pagination reads each one.
@Suite(.scratchDirectory, .serialized)
struct ListingGenericTests {
    /// The listing of each era and scope equals the catalog's tools of that scope, in catalog order, with each tool's
    /// derived annotations and a valid name, and a second connection reads the same bytes.
    @Test(arguments: [MCPClientEra.modern, .legacy], [GrantScope.read, .readAndSend])
    func listingMatchesTheCatalog(era: MCPClientEra, scope: GrantScope) async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
            let admitted = catalog.descriptors.filter { $0.baseScope <= scope.accessScope }
            let client = try await kit.client(scope, era: era)

            // Act
            let first = try await client.listing()
            try await client.disconnect()
            await client.stop()
            let again = try await kit.connect(as: kit.lastApprovedIdentity, era: era)
            let second = try await again.listing()
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(try first.decode([String].self, at: "tools") == admitted.map(\.name.rawValue))
            #expect(try first.decode([String].self, at: "invalid_names") == [])
            #expect(try ListedHints.of(first) == admitted.map { ListedHints(derivedFrom: $0) })
            #expect(try second.decode([String].self, at: "raw") == first.decode([String].self, at: "raw"))
            #expect(try first.decode([String].self, at: "raw").count == first.decode(Int.self, at: "pages"))
            #expect(try first.decode(Int.self, at: "pages") == (admitted.count + 7) / 8)
        }
    }
}

/// One listed tool's annotations as the SDK parsed them, or as 5.7's table derives them from the tool's effect.
struct ListedHints: Sendable, Equatable, CustomStringConvertible {
    /// The tool.
    let name: String
    /// `title`.
    let title: String?
    /// `readOnlyHint`.
    let readOnly: Bool?
    /// `destructiveHint`, absent for a read-only tool.
    let destructive: Bool?
    /// `idempotentHint`, absent for a read-only tool.
    let idempotent: Bool?
    /// `openWorldHint`.
    let openWorld: Bool?

    /// The hints 5.7's table gives `descriptor`'s effect, written out here rather than read from the catalog's own
    /// derivation, so a derivation that drifts from the table fails: Fabric's own records are read-only and closed-world,
    /// conversation and directory reads and waits read-only and open-world, and a command not read-only and open-world,
    /// destructive when it replaces or removes, idempotent unless it adds.
    init(derivedFrom descriptor: AccessToolDescriptor) {
        name = descriptor.name.rawValue
        title = descriptor.title
        switch descriptor.effect {
        case .readsLocalState:
            readOnly = true
            destructive = nil
            idempotent = nil
            openWorld = false
        case .reads, .waits:
            readOnly = true
            destructive = nil
            idempotent = nil
            openWorld = true
        case .command(let effect):
            readOnly = false
            openWorld = true
            switch effect {
            case .adds:
                destructive = false
                idempotent = false
            case .reachesState:
                destructive = false
                idempotent = true
            case .replaces, .removes:
                destructive = true
                idempotent = true
            }
        }
    }

    /// Hints from their parts.
    init(name: String, title: String?, readOnly: Bool?, destructive: Bool?, idempotent: Bool?, openWorld: Bool?) {
        self.name = name
        self.title = title
        self.readOnly = readOnly
        self.destructive = destructive
        self.idempotent = idempotent
        self.openWorld = openWorld
    }

    /// The hints of every tool in a `listing()` answer, in listing order.
    static func of(_ listing: JSONView) throws -> [ListedHints] {
        try listing.member("listed").elements().map { tool in
            let annotations = try? tool.member("annotations")
            return ListedHints(
                name: try tool.decode(String.self, at: "name"), title: try? annotations?.decode(String.self, at: "title"),
                readOnly: try? annotations?.decode(Bool.self, at: "readOnlyHint"), destructive: try? annotations?.decode(Bool.self, at: "destructiveHint"),
                idempotent: try? annotations?.decode(Bool.self, at: "idempotentHint"), openWorld: try? annotations?.decode(Bool.self, at: "openWorldHint"))
        }
    }

    /// The hints as a failure message shows them.
    var description: String {
        "\(name): title \(title ?? "-") readOnly \(String(describing: readOnly)) destructive \(String(describing: destructive)) "
            + "idempotent \(String(describing: idempotent)) openWorld \(String(describing: openWorld))"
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
