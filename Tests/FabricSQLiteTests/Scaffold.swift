import Testing

import FabricSQLite

/// Scaffold suite of `FabricSQLiteTests`; the owning package replaces it with real suites.
struct FabricSQLiteScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricSQLite"

        // Act
        let name = FabricSQLiteStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
