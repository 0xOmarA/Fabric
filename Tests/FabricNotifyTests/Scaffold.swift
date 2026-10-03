import Testing

import FabricNotify

/// Scaffold suite of `FabricNotifyTests`; the owning package replaces it with real suites.
struct FabricNotifyScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricNotify"

        // Act
        let name = FabricNotifyStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
