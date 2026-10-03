import Testing

import FabricE2EE

/// Scaffold suite of `FabricE2EETests`; the owning package replaces it with real suites.
struct FabricE2EEScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricE2EE"

        // Act
        let name = FabricE2EEStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
