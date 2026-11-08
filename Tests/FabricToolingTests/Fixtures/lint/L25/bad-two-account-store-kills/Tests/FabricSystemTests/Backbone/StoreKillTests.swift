import Testing

/// Two real kills of the account store.
struct StoreKillTests {
    /// The first kill.
    @Test func accountStoreSurvivesAKill() async throws {
        // Arrange
        let host = try await Host.launch(.app)

        // Act
        try await host.kill()

        // Assert
        #expect(try await host.exited())
    }

    /// The second kill.
    @Test func accountStoreSurvivesAnotherKill() async throws {
        // Arrange
        let host = try await Host.launch(.agent)

        // Act
        try await host.kill()

        // Assert
        #expect(try await host.exited())
    }
}
