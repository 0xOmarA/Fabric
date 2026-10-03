import Testing

import FabricTextLayout

/// Scaffold suite of `FabricTextLayoutTests`; the owning package replaces it with real suites.
struct FabricTextLayoutScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricTextLayout"

        // Act
        let name = FabricTextLayoutStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
