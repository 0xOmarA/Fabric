import Testing

import FabricPush

/// Scaffold suite of `FabricPushTests`; the owning package replaces it with real suites.
struct FabricPushScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricPush"

        // Act
        let name = FabricPushStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
