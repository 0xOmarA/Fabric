import Testing

import FabricAgentRole

/// Scaffold suite of `FabricAgentRoleTests`; the owning package replaces it with real suites.
struct FabricAgentRoleScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricAgentRole"

        // Act
        let name = FabricAgentRoleStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
