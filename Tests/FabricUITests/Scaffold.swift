import Testing

import FabricUI

/// Scaffold suite of `FabricUITests`; the owning package replaces it with real suites.
struct FabricUIScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricUI"

        // Act
        let name = FabricUIStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
