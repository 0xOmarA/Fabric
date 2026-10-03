import Testing

import FabricMedia

/// Scaffold suite of `FabricMediaTests`; the owning package replaces it with real suites.
struct FabricMediaScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricMedia"

        // Act
        let name = FabricMediaStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
