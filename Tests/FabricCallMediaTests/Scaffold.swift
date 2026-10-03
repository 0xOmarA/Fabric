import Testing

import FabricCallMedia

/// Scaffold suite of `FabricCallMediaTests`; the owning package replaces it with real suites.
struct FabricCallMediaScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricCallMedia"

        // Act
        let name = FabricCallMediaStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
