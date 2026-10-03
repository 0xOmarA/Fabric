import Testing

import FabricProtocol

/// Scaffold suite of `FabricProtocolTests`; the owning package replaces it with real suites.
struct FabricProtocolScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricProtocol"

        // Act
        let name = FabricProtocolStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
