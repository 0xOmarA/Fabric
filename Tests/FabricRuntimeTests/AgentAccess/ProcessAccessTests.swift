import FabricAPI
import FabricCore
@testable import FabricRuntime
import FabricTestScratchTesting
import Testing

/// `ProcessAccess` (agent access 2.6, CR-W12-53): readers and inboxes from the newest episode, and a request sender only
/// while an episode runs, so a directory read in `serving(.onDemand)` waits for the episode its demand starts (and the
/// call's deadline ends the wait) instead of using a coordinator no lease refreshes.
@Suite(.scratchDirectory)
struct ProcessAccessTests {
    /// With no episode a sender wait parks; switching an episode in hands it that episode's sender; after the episode
    /// ends a new wait parks again, and cancelling it answers `cancelled`.
    @Test func onDemandEpisodeVendsASenderWhileTheAppOwns() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent)
        let spare = try unit.processRuntime()
        let episode = try unit.processRuntime()
        let access = ProcessAccess(initial: spare.accounts)
        let account = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let idleBefore = await access.episodeRunning
        let waiting = Task { await access.requestSender(for: account) }

        // Act
        await access.switchTo(ProcessAccess.Episode(accounts: episode.accounts, sender: episode.environment.network.sender))
        let vended = await waiting.value
        await access.episodeEnded()
        let afterEnd = Task { await access.requestSender(for: account) }
        afterEnd.cancel()
        let cancelled = await afterEnd.value

        // Assert
        #expect(!idleBefore)
        guard case .sender(let sender) = vended, let silent = sender as? SilentHomeserver, let expected = episode.environment.network.sender as? SilentHomeserver else {
            Issue.record("the episode's sender was not vended")
            return
        }
        #expect(silent === expected)
        guard case .cancelled = cancelled else {
            Issue.record("a cancelled wait did not answer cancelled")
            return
        }
        #expect(await !access.episodeRunning)
    }
}
