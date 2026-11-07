import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// AA-T22 `newActionClassesNeedReview` (agent access 4.2 "No silent widening", 4.3): a grant whose `consentedClasses`
/// lacks a class the catalog offers does not list or run that class's tools; the generated sheet sentence of the
/// catalog's summary gains that class's clause; the review that extends `consentedClasses` lists the tool again.
@Suite(.scratchDirectory)
struct NewActionClassesTests {
    /// A catalog whose release added a membership tool to a reading and conversing catalog.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            NameLength.self
            ConverseProbe.self
            MembershipProbe.self
        }
    }

    /// Alice under Read and Send, consenting to `classes`.
    private static func standing(consenting classes: Set<ActionClass>) -> ClientStanding {
        AccessWorld.approved([
            AccessGrant(
                client: AccessWorld.client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend, consentedClasses: classes,
                generation: 1)
        ])
    }

    /// The grant approved before the membership tool existed lists neither it nor anything else of its class, and a
    /// call of it is `scope_insufficient` with nothing submitted.
    @Test func toolOfAClassNotConsentedToIsWithheld() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(try Self.catalog(), standings: ["approved": Self.standing(consenting: [.read, .converse])], facts: FixedFacts(accounts: [:], rooms: [:]))

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let call = await server.callTool(try AccessWorld.call("probe_membership", #"{"plan":"acts_membership","label":"a","wait_seconds":0}"#), for: AccessWorld.peer())

        // Assert
        #expect(listing.tools.map(\.name).sorted() == ["name_length", "probe_converse"])
        #expect(call.errorCode == "scope_insufficient")
        #expect(world.trace.entries(startingWith: "submit").isEmpty)
        await world.finish()
    }

    /// The summary of the new catalog offers the membership class, so the Read and Send sentence the review shows gains
    /// its clause, while the catalog without the tool says nothing of it.
    @Test func sentenceGainsTheNewClassesClause() throws {
        // Arrange
        let before = try AccessCatalog {
            NameLength.self
            ConverseProbe.self
        }
        let build = BuildStamp(bytes: [1])

        // Act
        let old = before.summary(build: build)?.sentence(for: .readAndSend)
        let new = try Self.catalog().summary(build: build)?.sentence(for: .readAndSend)

        // Assert
        #expect(old?.contains("join and leave conversations and answer invitations") == false)
        #expect(new?.contains("join and leave conversations and answer invitations") == true)
    }

    /// After the review extends the grant's consented classes with the membership class, the tool is listed again.
    @Test func reviewThatExtendsTheConsentListsTheTool() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(
            try Self.catalog(), standings: ["approved": Self.standing(consenting: [.read, .converse, .membership])], facts: FixedFacts(accounts: [:], rooms: [:]))

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))

        // Assert
        #expect(listing.tools.map(\.name).sorted() == ["name_length", "probe_converse", "probe_membership"])
        await world.finish()
    }
}
