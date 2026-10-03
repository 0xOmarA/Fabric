import Testing

import FabricStrings

/// Scaffold suite of `FabricStringsTests`; the owning package replaces it with real suites.
struct FabricStringsScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricStrings"

        // Act
        let name = FabricStringsStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
