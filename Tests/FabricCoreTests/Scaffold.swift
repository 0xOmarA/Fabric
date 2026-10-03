import Testing

import FabricCore

/// Scaffold suite of `FabricCoreTests`; the owning package replaces it with real suites.
struct FabricCoreScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricCore"

        // Act
        let name = FabricCoreStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
