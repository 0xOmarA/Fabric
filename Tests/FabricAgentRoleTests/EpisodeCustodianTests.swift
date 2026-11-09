import FabricAgentRole
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The agent's episodes share the process's one Keychain custodian (backbone 10.3; agent access 4.3): agent access signs
/// request rows and verifies grants with the keys of the runtime built at composition (`ProcessAccess`), while a running
/// episode's custody checks make an account's sealing key available. With a custodian per episode, the key an episode
/// made available was not the one agent access read, so every request row the agent wrote while an episode ran carried
/// no MAC and the app listed it as a damaged request (found by the W15.2 capability test
/// `grantsAndConsentInSettingsLetTheAgentReadAndRefuseItsSendAtReadOnly`).
@Suite(.scratchDirectory)
struct EpisodeCustodianTests {
    /// Two episodes' environments over the same parts hold one custodian, the one the parts hold, so a sealing key one
    /// episode makes available is available to every reader of the process.
    @Test func everyEpisodeSharesTheProcessKeychainCustodian() async throws {
        // Arrange
        let parts = try await AgentEpisodeFixture.parts(named: "custodian", time: ManualTimeSource().timeSource)

        // Act
        let composed = try AgentRuntimes.environment(of: parts, safetyPasses: AgentEventFeed())
        let episode = try AgentRuntimes.environment(of: parts, safetyPasses: AgentEventFeed())

        // Assert
        #expect(composed.custodian === episode.custodian)
    }
}
