import Testing

import FabricPresentation

/// Scaffold suite of `FabricPresentationTests`; the owning package replaces it with real suites.
struct FabricPresentationScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricPresentation"

        // Act
        let name = FabricPresentationStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
