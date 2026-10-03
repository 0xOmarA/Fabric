import Testing

import FabricAppRole

/// Scaffold suite of `FabricAppRoleTests`; the owning package replaces it with real suites.
struct FabricAppRoleScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricAppRole"

        // Act
        let name = FabricAppRoleStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
