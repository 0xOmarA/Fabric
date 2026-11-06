import FabricTestHarness
import Testing

/// Ends a peer with a kill.
struct PeerEndTests {
    /// The peer's exit is reported.
    @Test func peerExitIsReported() async throws {
        // Arrange
        let process = try ManagedProcess.launch(.python)

        // Act
        process.send(.kill)
        process.send(ProcessSignal.kill)

        // Assert
        #expect(await process.exited() != nil)
    }
}
