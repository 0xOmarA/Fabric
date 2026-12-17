import FabricAccount
import FabricAgentAccess
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Testing

/// Compare the SDK listing with the tools current grants and server capabilities allow.
@Suite(.scratchDirectory, .genericCaseSlot)
struct ListingGenericTests {
    /// The listing of each era and scope equals the catalog's tools of that scope, in catalog order, with each tool's
    /// derived annotations and a valid name, and a second connection reads the same bytes.
    @Test(arguments: [MCPClientEra.modern, .legacy], [GrantScope.read, .readAndSend])
    func listingMatchesTheCatalog(era: MCPClientEra, scope: GrantScope) async throws {
        try await MCPScenario.with { kit in
            let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries)
            #expect(Set(GenericCases.all.map(\.tool)) == Set(catalog.descriptors.map(\.name.rawValue)))
            let admitted = catalog.descriptors.filter { $0.baseScope <= scope.accessScope }
            let client = try await kit.client(scope, era: era, asks: .nothing)

            let first = try await client.listing()
            try await client.disconnect()
            await client.stop()
            let again = try await kit.connect(as: kit.lastApprovedIdentity, era: era)
            let second = try await again.listing()
            try await again.disconnect()
            await again.stop()

            let derived = admitted.map { ListedHints(derivedFrom: $0) }
            #expect(try first.decode([String].self, at: "tools") == admitted.map(\.name.rawValue))
            #expect(try first.decode([String].self, at: "invalid_names") == [])
            #expect(try ListedHints.of(first) == derived)
            #expect(try second.decode([String].self, at: "raw") == first.decode([String].self, at: "raw"))
            #expect(try first.decode([String].self, at: "raw").count == first.decode(Int.self, at: "pages"))
            #expect(try first.decode(Int.self, at: "pages") == 1)
        }
    }

    /// Under each `ListingCondition`, in each era, a Read and Send client's listing over every page names exactly the
    /// catalog's tools the condition leaves, in catalog order, with their derived annotations, and the condition
    /// withholds at least one tool, so the leg checks something.
    @Test(arguments: [MCPClientEra.modern, .legacy], ListingCondition.allCases)
    func listingFollowsTheGrantsConsentAndTheAccountsGates(era: MCPClientEra, condition: ListingCondition) async throws {
        try await MCPScenario.with { kit in
            let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries)
            let scoped = catalog.descriptors.filter { $0.baseScope <= .readAndSend }
            let client = try await kit.client(.readAndSend, era: era, consented: condition.consented, asks: .nothing)
            try await condition.arrange(kit)

            let listing = try await client.listing()
            try await client.disconnect()
            await client.stop()

            let listed = scoped.filter { !condition.withholds($0) }
            #expect(listed.count < scoped.count)
            #expect(try listing.decode([String].self, at: "tools") == listed.map(\.name.rawValue))
            #expect(try ListedHints.of(listing) == listed.map { ListedHints(derivedFrom: $0) })
            #expect(try listing.decode(Int.self, at: "pages") == 1)
        }
    }
}

/// What narrows a Read and Send client's listing below its scope (AA-G1's legs, W12.7i).
enum ListingCondition: String, Sendable, CaseIterable, RawValueTestArgument {
    /// The grant consents to reading and conversing only, as an older release whose catalog offered no other class
    /// left it: membership, profile, room settings and the step classes are withheld.
    case narrowerConsent
    /// The server manages the profile (`m.profile_fields` disabled), so setting one's name or picture fails its account
    /// gate: the profile tools are withheld.
    case failingGate

    /// The classes the grant consents to, `nil` for every class its scope admits.
    var consented: Set<ActionClass>? {
        switch self {
        case .narrowerConsent: [.read, .converse]
        case .failingGate: nil
        }
    }

    /// The account actions the condition makes fail: none for a consent, the profile's for the managed profile.
    var failingActions: Set<AccountAction> {
        switch self {
        case .narrowerConsent: []
        case .failingGate: [.setDisplayName, .removeDisplayName, .setProfilePhoto]
        }
    }

    /// Whether the condition withholds `tool`: a listed class the grant does not consent to, or an account gate on an
    /// action the condition makes fail.
    func withholds(_ tool: AccessToolDescriptor) -> Bool {
        if let consented, !tool.listedClasses.isSubset(of: consented) {
            return true
        }
        return tool.accountGates.contains { gate in
            switch gate {
            case .action(let action): failingActions.contains(action)
            }
        }
    }

    /// Sets the condition up after the client was approved: for the failing gate, the agent's listener rewrites
    /// `/capabilities` to disable `m.profile_fields`, and the app quits, so the agent owns alice's account and reads her
    /// server's facts through that listener at once (`ServerFactsLoop`), which the settle after the quit waits for.
    func arrange(_ kit: MCPScenario) async throws {
        switch self {
        case .narrowerConsent:
            return
        case .failingGate:
            _ = try await kit.agent.listener.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/capabilities$"),
                .rewrite([.set(path: "capabilities/m.profile_fields", value: ["enabled": false])]))
            try await kit.quitApp()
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
