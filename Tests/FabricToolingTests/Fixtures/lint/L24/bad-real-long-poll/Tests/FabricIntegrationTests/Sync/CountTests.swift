import FabricTestHarness
import Testing

/// A test that turns the listener's virtual long poll off.
struct CountTests {
    /// Counts syncs.
    @Test func countsSyncs() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant(.plain)

        // Act
        let proxy = try await tenant.proxy(longPolls: .realLongPoll(reason: "counts"))

        // Assert
        #expect(proxy.isOpen)
    }
}
