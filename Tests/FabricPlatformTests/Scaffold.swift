import Testing

import FabricPlatform

/// Scaffold suite of `FabricPlatformTests`; the owning package replaces it with real suites.
struct FabricPlatformScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricPlatform"

        // Act
        let name = FabricPlatformStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
