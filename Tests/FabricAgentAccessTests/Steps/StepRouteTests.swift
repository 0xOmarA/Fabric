import FabricAgentAccess
import FabricMCP
import FabricTestScratchTesting
import Testing

/// A step's route per `InteractionQuirks` and era (agent access 4.7): the URL route only for a client recorded as opening
/// custom-scheme URLs whose request declared URL elicitation, modern or 2025-11-25; never on 2025-06-18; the complete
/// waiting report otherwise.
@Suite(.scratchDirectory)
struct StepRouteTests {
    /// A recorded client gets the URL route of its request's era when the request declared URL elicitation.
    @Test func recordedClientGetsTheURLRouteOfItsEra() {
        // Arrange
        let june = RequestPeer(era: .legacy(.legacyJune), capabilities: ClientCapabilities(elicitation: [.form, .url], experimental: []), declaredClient: nil)

        // Act
        let routes = [AccessWorld.modernEliciting, AccessWorld.legacyEliciting, june].map { StepRoute(peer: $0, rendering: .opensCustomSchemes) }

        // Assert
        #expect(routes == [.modernURL, .legacyURL, .complete])
    }

    /// A client not recorded, or a request that declared no URL elicitation, gets the complete report in every era.
    @Test func unrecordedClientOrUndeclaredURLModeGetsTheCompleteReport() {
        // Arrange
        let formOnly = RequestPeer(era: .modern, capabilities: ClientCapabilities(elicitation: [.form], experimental: []), declaredClient: nil)

        // Act
        let routes = [
            StepRoute(peer: AccessWorld.modernEliciting, rendering: .refusesCustomSchemes),
            StepRoute(peer: AccessWorld.legacyEliciting, rendering: .refusesCustomSchemes), StepRoute(peer: formOnly, rendering: .opensCustomSchemes),
            StepRoute(peer: AccessWorld.modernBare, rendering: .opensCustomSchemes),
        ]

        // Assert
        #expect(routes == [.complete, .complete, .complete, .complete])
    }
}
