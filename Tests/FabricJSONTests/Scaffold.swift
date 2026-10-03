import Testing

import FabricJSON

/// Scaffold suite of `FabricJSONTests`; the owning package replaces it with real suites.
struct FabricJSONScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricJSON"

        // Act
        let name = FabricJSONStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
