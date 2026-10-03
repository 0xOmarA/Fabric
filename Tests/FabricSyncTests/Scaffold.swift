import Testing

import FabricSync

/// Scaffold suite of `FabricSyncTests`; the owning package replaces it with real suites.
struct FabricSyncScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricSync"

        // Act
        let name = FabricSyncStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
