import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// `RegistryGrantPresence` (agent access 8.2): the arrival-journal switch each account's owner reads from the registry's
/// `agent_access` module, the same rule `AgentAccessGrants` answers with, opened at the first read.
@Suite(.scratchDirectory)
struct RegistryGrantPresenceTests {
    /// An account a grant row names records while agent access is on; another account, and the same one once agent
    /// access is off, do not.
    @Test func journalRecordsForAGrantedAccountWhileAgentAccessIsOn() async throws {
        // Arrange
        let world = try await GrantWorld.make("presence")
        try await world.approve(on: [GrantWorld.alice])
        let presence = RegistryGrantPresence(paths: world.paths, profile: .host)

        // Act
        let granted = await presence.journal(for: GrantWorld.alice)
        let other = await presence.journal(for: GrantWorld.bob)
        try await DevicePreferences.open(world.paths, profile: .host, signals: world.signals).setAgentAccess(.off)
        let off = await presence.journal(for: GrantWorld.alice)

        // Assert
        #expect(granted == .recording)
        #expect(other == .off)
        #expect(off == .off)
    }
}
