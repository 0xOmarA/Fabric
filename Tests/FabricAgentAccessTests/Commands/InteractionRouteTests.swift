import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Interaction by re-entry is chosen per request from its `RequestPeer` (agent access 4.7, 7.4, 3.6): MRTR for a
/// modern request that declared form elicitation, the legacy adapter for a legacy session that declared it, and the
/// token fallback for a request that declared none or a client that declares it without rendering it.
@Suite(.scratchDirectory)
struct InteractionRouteTests {
    /// Each era and declaration picks its route, and a client in `InteractionQuirks` gets the token fallback
    /// whatever it declared.
    @Test func routeFollowsTheRequestsOwnDeclarationAndTheClientsQuirk() {
        // Arrange
        let form = ClientCapabilities(elicitation: [.form], experimental: [])
        let urlOnly = ClientCapabilities(elicitation: [.url], experimental: [])
        let peers = [
            RequestPeer(era: .modern, capabilities: form, declaredClient: nil), RequestPeer(era: .legacy(.legacy), capabilities: form, declaredClient: nil),
            RequestPeer(era: .modern, capabilities: .none, declaredClient: nil), RequestPeer(era: .modern, capabilities: urlOnly, declaredClient: nil),
        ]

        // Act
        let rendering = peers.map { InteractionRoute(peer: $0, rendering: .rendersWhatItDeclares) }
        let quirky = peers.map { InteractionRoute(peer: $0, rendering: .ignoresElicitation) }

        // Assert
        #expect(rendering == [.inputRequired, .legacyElicitation, .tokenFallback, .tokenFallback])
        #expect(quirky == [.tokenFallback, .tokenFallback, .tokenFallback, .tokenFallback])
    }

    /// One connection gets the route of each request: a modern call declaring form elicitation is answered by MRTR,
    /// the next call on the same connection declaring none gets the token fallback (AA-I11's unit twin).
    @Test func eachCallOnOneConnectionGetsItsOwnRequestsRoute() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(try AccessCatalog { RouteProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
        let arguments = try JSONDocument.parse(Array("{}".utf8))
        let declaring = ToolCall(
            name: "route_probe", arguments: arguments.root,
            peer: RequestPeer(era: .modern, capabilities: ClientCapabilities(elicitation: [.form], experimental: []), declaredClient: nil),
            line: LineSequence(1), inputResponses: [:], requestState: nil, progress: nil)
        let silent = ToolCall(
            name: "route_probe", arguments: arguments.root, peer: RequestPeer(era: .modern, capabilities: .none, declaredClient: nil),
            line: LineSequence(2), inputResponses: [:], requestState: nil, progress: nil)

        // Act
        let first = await server.callTool(declaring, for: AccessWorld.peer())
        let second = await server.callTool(silent, for: AccessWorld.peer())
        await world.finish()

        // Assert
        #expect(first.value(at: "outcome", "kind") == "input_required")
        #expect(second.value(at: "outcome", "kind") == "token_fallback")
    }
}
