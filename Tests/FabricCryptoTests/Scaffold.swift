import Testing

import FabricCrypto

/// Scaffold suite of `FabricCryptoTests`; the owning package replaces it with real suites.
struct FabricCryptoScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricCrypto"

        // Act
        let name = FabricCryptoStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
