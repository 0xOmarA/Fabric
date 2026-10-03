import Testing

import FabricRuntime

/// Scaffold suite of `FabricRuntimeTests`; the owning package replaces it with real suites.
struct FabricRuntimeScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricRuntime"

        // Act
        let name = FabricRuntimeStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
