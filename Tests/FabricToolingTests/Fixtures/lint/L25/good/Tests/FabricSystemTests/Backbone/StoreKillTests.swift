import Testing

/// The account store's one real kill.
struct StoreKillTests {
    /// The kill.
    @Test func accountStoreSurvivesAKill() async throws {
        // Arrange
        let host = try await Host.launch(.app)

        // Act
        try await host.kill()

        // Assert
        #expect(try await host.exited())
    }
}
