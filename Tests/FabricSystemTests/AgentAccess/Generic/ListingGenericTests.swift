import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// AA-G1 `listingMatchesTheCatalog` (agent access 17.5) over the catalog the fixture host serves, production's tools and
/// every fixture's, as far as W12.7f builds it: for a client approved at each scope, in each era, `tools/list` over
/// every page names exactly the catalog's tools that scope admits, in catalog order; each tool carries the annotations
/// 5.7's table derives from its effect, never hand-written ones; every name passes the SDK's own `validate_tool_name`;
/// and a second connection of the same client receives the listing byte for byte. The fixture host pages its listings
/// at 8 (7.1), so the listing spans pages and the SDK's own pagination reads each one.
///
/// The served tools cover every row of 5.7's table (Fabric's records; conversation reads, whose row `waits` shares; and
/// commands that add, reach a state, replace and remove), and the test fails if they stop doing so, so a derivation
/// that drifts from the table for any row fails here. No served tool's effect is `waits` itself until W12.8's
/// `wait_for_events`, whose AA-G1 runs over the production catalog.
///
/// Not built here, and owed by PLAN W12.7i: the listing under consented classes narrower than the scope admits (the
/// app's writer consents to every class a scope admits, so no grant here withholds a class) and under a failing gate
/// (alice holds the only account gate the catalog declares, and room gates count as holding when listing, 5.6), with
/// the gate witnesses of W12.7h.
///
/// One suite over era and scope, not generated per scenario file: the listing is one answer over the whole catalog. Each
/// case builds its own `ProcessRig`, scratch scope (`.scratchDirectory`) and `ServerFarm` tenant (`MCPScenario.with`),
/// so the cases run side by side, without `.serialized`; each holds one of the generic cases' slots while it runs
/// (`.genericCaseSlot`, its reason at `GenericCaseSlots`).
@Suite(.scratchDirectory, .genericCaseSlot)
struct ListingGenericTests {
    /// The listing of each era and scope equals the catalog's tools of that scope, in catalog order, with each tool's
    /// derived annotations and a valid name, and a second connection reads the same bytes.
    @Test(arguments: [MCPClientEra.modern, .legacy], [GrantScope.read, .readAndSend])
    func listingMatchesTheCatalog(era: MCPClientEra, scope: GrantScope) async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            try GenericCaseSlots.required()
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
            let derived = admitted.map { ListedHints(derivedFrom: $0) }
            #expect(Set(derived.map(\.row)) == scope.hintRows)
            #expect(try first.decode([String].self, at: "tools") == admitted.map(\.name.rawValue))
            #expect(try first.decode([String].self, at: "invalid_names") == [])
            #expect(try ListedHints.of(first) == derived)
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
    /// destructive when it replaces or removes, idempotent unless it adds. A query tool with a raising rule takes the
    /// rule's effect, since the hints describe what the tool may do (5.7; `fixture_raise`).
    init(derivedFrom descriptor: AccessToolDescriptor) {
        name = descriptor.name.rawValue
        title = descriptor.title
        if let raise = descriptor.raises.first {
            readOnly = false
            openWorld = true
            switch raise.effect {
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
            return
        }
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

    /// The row of 5.7's table these hints are, by everything but the name and title.
    var row: HintRow {
        HintRow(readOnly: readOnly, destructive: destructive, idempotent: idempotent, openWorld: openWorld)
    }

    /// The hints as a failure message shows them.
    var description: String {
        "\(name): title \(title ?? "-") readOnly \(String(describing: readOnly)) destructive \(String(describing: destructive)) "
            + "idempotent \(String(describing: idempotent)) openWorld \(String(describing: openWorld))"
    }
}

/// One row of 5.7's annotation table: the hints a tool's effect derives, whatever its name.
struct HintRow: Sendable, Hashable {
    /// `readOnlyHint`.
    let readOnly: Bool?
    /// `destructiveHint`.
    let destructive: Bool?
    /// `idempotentHint`.
    let idempotent: Bool?
    /// `openWorldHint`.
    let openWorld: Bool?

    /// Fabric's own records (`readsLocalState`).
    static let localRecords = HintRow(readOnly: true, destructive: nil, idempotent: nil, openWorld: false)
    /// Conversation, people and directory reads and waits (`reads`, `waits`).
    static let worldReads = HintRow(readOnly: true, destructive: nil, idempotent: nil, openWorld: true)
    /// A command that adds.
    static let adds = HintRow(readOnly: false, destructive: false, idempotent: false, openWorld: true)
    /// A command that reaches a state.
    static let reachesState = HintRow(readOnly: false, destructive: false, idempotent: true, openWorld: true)
    /// A command that replaces or removes.
    static let replacesOrRemoves = HintRow(readOnly: false, destructive: true, idempotent: true, openWorld: true)
}

extension GrantScope {
    /// The rows of 5.7's table the fixture host's listing covers at this scope: both read rows Read Only, with the
    /// `adds` row of `fixture_raise`, a Read Only tool whose raising rule adds; every row with sending.
    var hintRows: Set<HintRow> {
        switch self {
        case .read: [.localRecords, .worldReads, .adds]
        case .readAndSend: [.localRecords, .worldReads, .adds, .reachesState, .replacesOrRemoves]
        }
    }

    /// The catalog's scope of the same name.
    var accessScope: AccessScope {
        switch self {
        case .read: .read
        case .readAndSend: .readAndSend
        }
    }
}
