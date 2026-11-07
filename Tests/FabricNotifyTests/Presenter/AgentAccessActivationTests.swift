import FabricCore
import FabricNotify
import FabricStore
import Testing

/// The agent-access entries of `ActivationURL` (agent access 4.4 step 4, 4.7; CR-W14-29): a request's code with its
/// notice's token, a step's id with its token, and an operation's account and command each encode and decode, carry no
/// Matrix identifier, and a malformed token or code is refused rather than opening a default place.
struct AgentAccessActivationTests {
    /// Sixteen bytes of `byte`.
    private static func bytes(_ byte: UInt8) -> ActivationBytes {
        ActivationBytes(bytes: Array(repeating: byte, count: 16))!
    }

    /// Each agent-access destination decodes to what it encodes, and no URL holds a Matrix sigil.
    @Test func agentAccessUrlsRoundTripWithoutMatrixIdentifiers() throws {
        // Arrange
        let destinations: [ActivationDestination] = [
            .agentAccess(.request(code: ActivationRequestCode("K7Q-42F")!, token: Self.bytes(0xA5))),
            .agentAccess(.step(step: Self.bytes(1), token: Self.bytes(0xFE))),
            .agentAccess(.operation(account: try AccountKey("0123456789abcdef0123456789abcdef"), command: try CommandID(bytes: Array(repeating: 3, count: 16)))),
        ]

        // Act
        let texts = destinations.map { ActivationURL($0).text }
        let decoded = try texts.map { text throws in try ActivationURL(parsing: text).destination }

        // Assert
        #expect(decoded == destinations)
        #expect(texts.allSatisfy { !$0.contains("@") && !$0.contains("!") && !$0.contains("#") })
        #expect(texts[0] == "x-fabric-open://n?v=1&k=agentRequest&c=K7Q-42F&o=" + String(repeating: "a5", count: 16))
    }

    /// A short, upper-case or missing token and a code with other characters are malformed.
    @Test(arguments: [
        "x-fabric-open://n?v=1&k=agentRequest&c=K7Q-42F&o=" + String(repeating: "a", count: 31),
        "x-fabric-open://n?v=1&k=agentRequest&c=K7Q-42F&o=" + String(repeating: "A5", count: 16),
        "x-fabric-open://n?v=1&k=agentRequest&c=k7q-42f&o=" + String(repeating: "a5", count: 16),
        "x-fabric-open://n?v=1&k=agentStep&s=" + String(repeating: "01", count: 16),
        "x-fabric-open://n?v=1&k=agentOperation&a=0123456789abcdef0123456789abcdef&c=" + String(repeating: "0", count: 30),
    ])
    func malformedAgentAccessUrlsAreRefused(text: String) {
        // Arrange
        let parse = { () throws(ActivationURLError) -> ActivationURL in try ActivationURL(parsing: text) }

        // Act
        let result = Result(catching: parse)

        // Assert
        #expect(throws: ActivationURLError.malformed) { try result.get() }
    }
}
