import Testing

import FabricNet

/// Scaffold suite of `FabricNetTests`; the owning package replaces it with real suites.
struct FabricNetScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricNet"

        // Act
        let name = FabricNetStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
