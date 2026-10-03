import Testing

import FabricAPI

/// Scaffold suite of `FabricAPITests`; the owning package replaces it with real suites.
struct FabricAPIScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricAPI"

        // Act
        let name = FabricAPIStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
