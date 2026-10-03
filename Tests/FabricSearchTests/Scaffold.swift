import Testing

import FabricSearch

/// Scaffold suite of `FabricSearchTests`; the owning package replaces it with real suites.
struct FabricSearchScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricSearch"

        // Act
        let name = FabricSearchStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
