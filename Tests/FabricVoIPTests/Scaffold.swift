import Testing

import FabricVoIP

/// Scaffold suite of `FabricVoIPTests`; the owning package replaces it with real suites.
struct FabricVoIPScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricVoIP"

        // Act
        let name = FabricVoIPStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
