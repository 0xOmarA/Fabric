import Testing

import FabricAccount

/// Scaffold suite of `FabricAccountTests`; the owning package replaces it with real suites.
struct FabricAccountScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricAccount"

        // Act
        let name = FabricAccountStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
