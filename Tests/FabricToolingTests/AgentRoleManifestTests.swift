import FabricTestScratchTesting
import Testing

/// The agent role of the one executable reaches no app-only code in the evaluated target graph.
@Suite(.scratchDirectory)
struct AgentRoleManifestTests {
    /// The targets the agent role's closure must never contain (backbone G3).
    private static let appOnly: Set<String> = [
        "FabricPresentation", "FabricUI", "FabricTextLayout", "FabricMedia", "FabricCallMedia", "WebRTC", "FabricAppRole",
        "FabricTestHarness", "FabricTestDoubles", "FabricTestScratch", "FabricTestScratchTesting", "FabricTestTime",
        "FabricTestStore", "FabricTestServer", "FabricTestViews",
    ]

    /// G3 on the evaluated manifest: the transitive closure of `FabricAgentRole` holds the runtime and the platform
    /// adapters and none of the UI, media, WebRTC, app-role or test-support targets.
    @Test func agentRoleClosureExcludesAppOnlyTargets() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()

        // Act
        let closure = manifest.closure(of: "FabricAgentRole")

        // Assert
        #expect(closure.contains("FabricRuntime"))
        #expect(closure.contains("FabricPlatform"))
        #expect(closure.isDisjoint(with: Self.appOnly))
        #expect(manifest.closure(of: "FabricAppRole").contains("FabricUI"))
    }
}
