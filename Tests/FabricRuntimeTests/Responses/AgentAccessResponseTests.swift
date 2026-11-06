import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import Testing

/// The agent-access routes of the shared response decoding (agent access 4.4 step 4, 4.7; CR-W14-29): a click on a
/// `fab1.a.` notice opens the URL it carries in either role, and a dismissal does nothing.
struct AgentAccessResponseTests {
    /// A request notice's URL.
    private static let url = ActivationURL(
        .agentAccess(.request(code: ActivationRequestCode("K7Q-42F")!, token: ActivationBytes(bytes: Array(repeating: 0xA5, count: 16))!)))

    /// A delivered response to a request notice with `action`.
    private static func delivered(_ action: ResponseAction) throws -> DeliveredResponse {
        DeliveredResponse(
            identifier: try NotificationIdentifier("fab1.a.request.0707"), category: .known(.agentRequest), action: action, activation: .present(url.text))
    }

    /// The click decodes as the agent-access URL and the router's effect opens it.
    @Test func clickOpensTheNoticesUrl() async throws {
        // Arrange
        let response = try Self.delivered(.defaultClick)

        // Act
        let decoded = NotificationResponse.decode(response)

        // Assert
        #expect(decoded == .agentAccess(Self.url))
    }

    /// A dismissal decodes as nothing to do.
    @Test func dismissalDoesNothing() throws {
        // Arrange
        let response = try Self.delivered(.dismissed)

        // Act
        let decoded = NotificationResponse.decode(response)

        // Assert
        #expect(decoded == .dismissed)
    }
}
