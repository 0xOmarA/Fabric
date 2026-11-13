import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Where a web link a person opens goes: the default browser in the shipping app, and in a test copy a recorder in the
/// copy's own data root, which a row reads from outside, so a row's real click on a link never opens this Mac's browser.
@MainActor
@Suite(.scratchDirectory)
struct ExternalLinksTests {
    /// The shipping app opens links in the default browser; every test copy records them in `opened-links.txt` of its
    /// own data root, whatever its environment asks.
    @Test func everyTestCopyRecordsLinksAndTheShippingAppOpensThem() throws {
        // Arrange
        let environment = AppLaunchOptionsTests.isolated([:])

        // Act
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: environment, benchmarks: .excluded)

        // Assert
        #expect(suite.links == .recorded(URL(filePath: "/Volumes/Scratch/suite/root/opened-links.txt")))
        #expect(AppLaunchOptions.production.links == .system)
    }

    /// The recorder appends each opened link on a line of its own and opens nothing.
    @Test func recorderAppendsEachLinkOnALine() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "links")
        let file = folder.appending(path: AppLinkOpening.recordFileName)
        let opener = AppLinkOpening.recorded(file).opener()

        // Act
        opener.open(try #require(URL(string: "https://example.com/a")))
        opener.open(try #require(URL(string: "http://127.0.0.1:8080/page.html")))
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        #expect(opener is RecordedLinkOpener)
        #expect(lines == ["https://example.com/a", "http://127.0.0.1:8080/page.html"])
    }
}
