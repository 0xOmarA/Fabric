import Testing

import FabricStore

/// Scaffold suite of `FabricStoreTests`; the owning package replaces it with real suites.
struct FabricStoreScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricStore"

        // Act
        let name = FabricStoreStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
