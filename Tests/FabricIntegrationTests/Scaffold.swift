import Testing

import FabricRuntime

/// Scaffold suite of `FabricIntegrationTests`; the owning packages replace it with their folders of real suites.
struct FabricIntegrationTestsScaffold {
    /// Proves the target links into its test bundle.
    @Test func runtimeStubReportsItsModuleName() {
        // Arrange
        let expected = "FabricRuntime"

        // Act
        let name = FabricRuntimeStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
