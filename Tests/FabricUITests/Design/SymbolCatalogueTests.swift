import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Where the custom symbols load from (DESIGN.md 2.8, A.6; CR-W14-55): the main bundle when its own asset catalogue
/// holds them, as `build/Fabric.app`'s does, else FabricUI's resource bundle beside the runner; and no catalogue
/// anywhere is an answer, never a trap (SwiftPM's `Bundle.module` traps when its bundle is missing).
@Suite(.scratchDirectory)
struct SymbolCatalogueTests {
    /// With no catalogue in the main bundle, beside it or beside FabricUI's image, the lookup answers nil and the
    /// custom symbol is simply not drawn.
    @Test func symbolCatalogueLookupAnswersNilWhereNoCatalogueIs() throws {
        // Arrange
        let empty = try #require(Bundle(url: try TestScratch.newFolder(named: "no-catalogue")))

        // Act
        let found = SymbolCatalogue.locate(main: empty, module: empty)

        // Assert
        #expect(found == nil)
    }

    /// A main bundle whose own catalogue holds the symbols (the assembled app) is the answer, before any resource
    /// bundle; a main bundle without them (a runner in the build products folder) leads to FabricUI's resource bundle
    /// beside it.
    @Test func symbolCatalogueIsTheAppItselfOrTheResourceBundleBesideTheRunner() throws {
        // Arrange
        let built = try #require(SymbolCatalogue.bundle)
        let products = try TestScratch.newFolder(named: "products")
        let copy = products.appending(path: SymbolCatalogue.resourceBundleName)
        try FileManager.default.copyItem(at: built.bundleURL, to: copy)
        let runner = try #require(Bundle(url: products))
        let elsewhere = try #require(Bundle(url: try TestScratch.newFolder(named: "elsewhere")))

        // Act
        let asApp = SymbolCatalogue.locate(main: built, module: elsewhere)
        let besideRunner = SymbolCatalogue.locate(main: runner, module: elsewhere)

        // Assert
        #expect(asApp?.bundleURL == built.bundleURL)
        #expect(besideRunner?.bundleURL.resolvingSymlinksInPath().pathComponents == copy.resolvingSymlinksInPath().pathComponents)
        #expect(besideRunner.map(SymbolCatalogue.holdsCatalogue) == true)
    }
}

