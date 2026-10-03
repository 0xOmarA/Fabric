import Testing

import FabricWork

/// Scaffold suite of `FabricWorkTests`; the owning package replaces it with real suites.
struct FabricWorkScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricWork"

        // Act
        let name = FabricWorkStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
