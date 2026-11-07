import FabricAppRole
import FabricCore
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import Testing

/// The app's composition root hands its runtime the registry's grant presence (agent access 8.2): `AppProcess`'s
/// environment switches an account's arrival journal on from the registry's grant rows, so the app's owner journals a
/// granted account from its acquisition on, as the agent's does.
@MainActor
@Suite(.scratchDirectory)
struct AppGrantPresenceCompositionTests {
    /// An account a grant row names records and another does not.
    @Test func processEnvironmentSwitchesTheArrivalJournalFromTheRegistrysGrantRows() async throws {
        // Arrange
        let scene = try AppScene()
        let process = try await AppProcess.open(scene.system)
        let granted = try AccountKey("11111111111111111111111111111111")
        let other = try AccountKey("22222222222222222222222222222222")
        try await GrantRows.write(naming: granted, under: scene.system.paths)

        // Act
        let grantedJournal = await process.environment.grantPresence.journal(for: granted)
        let otherJournal = await process.environment.grantPresence.journal(for: other)

        // Assert
        #expect(grantedJournal == .recording)
        #expect(otherJournal == .off)
    }
}
