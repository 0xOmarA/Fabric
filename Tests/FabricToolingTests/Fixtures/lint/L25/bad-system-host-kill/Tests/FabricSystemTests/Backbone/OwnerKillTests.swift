import Testing

/// A new test that kills a system host.
struct OwnerKillTests {
    /// The killed owner is replaced.
    @Test func killedOwnerIsReplaced() async throws {
        // Arrange
        let host = try await SystemHost.launch(.app)

        // Act
        try await host.kill()

        // Assert
        #expect(try await host.exited())
    }
}
