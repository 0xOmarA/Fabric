import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// `tools/list` (agent access 5.6): ungated before approval; after it, gated per granted account with the `account`
/// argument narrowed to the accounts a tool works on; a function of the principal and its grants alone.
@Suite(.scratchDirectory)
struct ListingTests {
    /// The test tools.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            NameLength.self
            GatedRoomRead.self
        }
    }

    /// Alice's two accounts, Read Only; the work account's server manages display names, so the display-name gate fails
    /// there.
    private static func server(standing: ClientStanding) throws -> AccessServer {
        let managed = AccessWorld.member(ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"])))
        return AccessWorld.server(
            try catalog(), standing: standing,
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member(), AccessWorld.aliceWorkKey: managed], rooms: [:]))
    }

    /// Both grants.
    private static let bothGrants = AccessWorld.approved([
        AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read),
        AccessWorld.grant(AccessWorld.aliceWork, key: AccessWorld.aliceWorkKey, scope: .read),
    ])

    /// The `account` property of a listed tool's input schema.
    private static func accountProperty(of tool: ToolDescriptor?) -> JSONObject? {
        guard case .object(let root)? = tool?.inputSchema, case .object(let properties)? = root["properties"],
            case .object(let account)? = properties["account"]
        else {
            return nil
        }
        return account
    }

    /// The `required` list of a listed tool's input schema.
    private static func required(of tool: ToolDescriptor?) -> JSONValue? {
        guard case .object(let root)? = tool?.inputSchema else {
            return nil
        }
        return root["required"]
    }

    /// Before approval every tool is listed with its declared schema, whatever the gates say.
    @Test func unapprovedClientIsListedEveryToolUngated() async throws {
        // Arrange
        let server = try Self.server(standing: .notApproved(AccessWorld.client))

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))

        // Assert
        #expect(listing.tools.map(\.name) == ["name_length", "gated_room_read"])
        #expect(Self.accountProperty(of: listing.tools.first)?["enum"] == nil)
    }

    /// After approval a tool is listed on the accounts whose account gate holds: `gated_room_read` only on the
    /// account whose server allows display names, with `account` an optional one-value enum; `name_length` on both,
    /// with `account` required.
    @Test func approvedClientIsListedToolsOnTheAccountsWhereTheyWork() async throws {
        // Arrange
        let server = try Self.server(standing: Self.bothGrants)

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let gated = listing.tools.first { $0.name == "gated_room_read" }
        let named = listing.tools.first { $0.name == "name_length" }

        // Assert
        #expect(Self.accountProperty(of: gated)?["enum"] == ["@alice:example.org"])
        #expect(Self.required(of: gated) == ["conversation"])
        #expect(Self.accountProperty(of: named)?["enum"] == ["@alice:example.org", "@alice:work.example.org"])
        #expect(Self.required(of: named) == ["account", "name"])
    }

    /// A tool with no account gate needs no account fact, so an account whose facts cannot be read still offers it:
    /// with facts for alice only, `name_length` is listed with `account` required and offering both alice and bob,
    /// while `gated_room_read`, whose gate needs the facts, is offered on alice alone.
    @Test func ungatedToolStaysListedOnAnAccountWhoseFactsCannotBeRead() async throws {
        // Arrange
        let server = AccessWorld.server(
            try Self.catalog(), standing: AccessWorld.aliceAndBob,
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member()], rooms: [:]))

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let named = listing.tools.first { $0.name == "name_length" }
        let gated = listing.tools.first { $0.name == "gated_room_read" }

        // Assert
        #expect(Self.accountProperty(of: named)?["enum"] == ["@alice:example.org", "@bob:example.org"])
        #expect(Self.required(of: named) == ["account", "name"])
        #expect(Self.accountProperty(of: gated)?["enum"] == ["@alice:example.org"])
    }

    /// A tool whose only account gate sits under `.when` is listed without reading the account's facts: on a single
    /// account whose facts cannot be read, `checked_accounts` is listed while `gated_room_read`, whose display-name
    /// gate decides its listing, is not.
    @Test func toolWhoseOnlyAccountGateIsConditionalStaysListedOnAnAccountWhoseFactsCannotBeRead() async throws {
        // Arrange
        let server = AccessWorld.server(
            try AccessCatalog {
                CheckedAccounts.self
                GatedRoomRead.self
            }, standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            facts: FixedFacts(accounts: [:], rooms: [:]))

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))

        // Assert
        #expect(listing.tools.map(\.name) == ["checked_accounts"])
    }

    /// Two connections of the same principal get identical listings, and a page cursor Fabric never gave is invalid.
    @Test func listingDependsOnThePrincipalAloneAndRefusesForeignCursors() async throws {
        // Arrange
        let server = try Self.server(standing: Self.bothGrants)

        // Act
        let first = try await server.listTools(for: AccessWorld.peer(connection: 1), page: ListPage(cursor: nil))
        let second = try await server.listTools(for: AccessWorld.peer(connection: 2), page: ListPage(cursor: nil))
        let foreign = await #expect(throws: MCPFault.self) {
            try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: "page-2"))
        }

        // Assert
        #expect(first == second)
        #expect(foreign?.code == .invalidParams)
    }

    /// `tools/list` pages (7.1): at the fixture host's size of 8, ten tools come as a page of eight with a cursor and
    /// a page of two without one, every tool once and in catalog order; the cursor pages only for the client it was given
    /// to, so another client sending it gets `-32602`.
    @Test func listingPagesAndItsCursorPagesOnlyForItsClient() async throws {
        // Arrange
        let other = ClientKey(sha256Digest: Array(repeating: 9, count: 32))
        let server = CommandWorld().server(
            try AccessCatalog {
                NameLength.self
                GatedRoomRead.self
                NoArguments.self
                DisplayNameAccounts.self
                GrantedAccounts.self
                CheckedAccounts.self
                HeldCall.self
                HeldWait.self
                NumberPages.self
                StalledRead.self
            }, grants: FixedGrants(standings: ["approved": .notApproved(AccessWorld.client), "other": .notApproved(other)]),
            facts: FixedFacts(accounts: [:], rooms: [:]), listPageSize: .fixtureCatalog)

        // Act
        let first = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let second = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: first.next))
        let foreign = await #expect(throws: MCPFault.self) {
            try await server.listTools(for: AccessWorld.peer("other"), page: ListPage(cursor: first.next))
        }

        // Assert
        #expect(first.tools.map(\.name) == [
            "name_length", "gated_room_read", "no_arguments", "display_name_accounts", "granted_accounts", "checked_accounts", "held_call", "held_wait",
        ])
        #expect(second.tools.map(\.name) == ["number_pages", "stalled_read"])
        #expect(second.next == nil)
        #expect(foreign?.code == .invalidParams)
    }

    /// Annotations come from the effect and, for a tool with a raising rule, from the rule's effect: `name_length`
    /// reads Fabric's own state (read-only, closed world), `gated_room_read` may publish a receipt (not read-only,
    /// not destructive, idempotent).
    @Test func annotationsDeriveFromTheEffectAndTheRaisingRule() async throws {
        // Arrange
        let server = try Self.server(standing: .notApproved(AccessWorld.client))

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))

        // Assert
        #expect(
            listing.tools.first?.annotations
                == ["title": "Name Length", "readOnlyHint": true, "openWorldHint": false])
        #expect(
            listing.tools.last?.annotations
                == ["title": "Gated Room Read", "readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": true])
    }
}
