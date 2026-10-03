import Testing

import FabricRichText

/// Scaffold suite of `FabricRichTextTests`; the owning package replaces it with real suites.
struct FabricRichTextScaffold {
    /// Proves the target links into its test bundle.
    @Test func stubReportsItsModuleName() {
        // Arrange
        let expected = "FabricRichText"

        // Act
        let name = FabricRichTextStub.moduleName

        // Assert
        #expect(name == expected)
    }
}
