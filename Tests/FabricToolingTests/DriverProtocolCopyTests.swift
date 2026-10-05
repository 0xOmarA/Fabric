import FabricTestScratchTesting
import Foundation
import Testing

/// The test driver's wire types exist twice, because a test target cannot import an executable: in
/// `Sources/FabricTestDriver/Channel/DriverProtocol.swift` and in the platform suite's
/// `Tests/Platform/Support/DriverProtocol.swift` (PN 4.2; ES 1.13.7). Both rely on synthesised `Codable`, so they agree
/// on the wire exactly while their declarations are identical; only the header comments may differ.
@Suite(.scratchDirectory)
struct DriverProtocolCopyTests {
    /// The driver's own declarations.
    static let driverCopy = Tooling.repositoryRoot.appending(path: "Sources/FabricTestDriver/Channel/DriverProtocol.swift")

    /// The suite's copy.
    static let suiteCopy = Tooling.repositoryRoot.appending(path: "Tests/Platform/Support/DriverProtocol.swift")

    /// Below their header comments the two files are the same text.
    @Test func suiteCopyOfTheDriverProtocolMatchesTheDriverDeclarations() throws {
        // Arrange
        let driver = try String(contentsOf: Self.driverCopy, encoding: .utf8)
        let suite = try String(contentsOf: Self.suiteCopy, encoding: .utf8)

        // Act
        let driverDeclarations = DriverProtocolText.declarations(of: driver)
        let suiteDeclarations = DriverProtocolText.declarations(of: suite)

        // Assert
        #expect(driverDeclarations.contains("enum DriverCommand: Codable, Equatable {"))
        #expect(suiteDeclarations == driverDeclarations)
    }

    /// The comparison cannot pass vacuously: one changed case in the copy makes the declarations differ, while a
    /// different header comment alone does not.
    @Test func changedCaseInTheCopyIsADifferenceButAChangedHeaderIsNot() throws {
        // Arrange
        let driver = try String(contentsOf: Self.driverCopy, encoding: .utf8)
        let reheaded = "// Another header.\n//\n// Another paragraph.\n\n" + DriverProtocolText.declarations(of: driver)
        let drifted = driver.replacing("case restoreAll\n", with: "case restoreEverything\n")

        // Act
        let headerOnly = DriverProtocolText.declarations(of: reheaded)
        let changedCase = DriverProtocolText.declarations(of: drifted)

        // Assert
        #expect(drifted != driver)
        #expect(headerOnly == DriverProtocolText.declarations(of: driver))
        #expect(changedCase != DriverProtocolText.declarations(of: driver))
    }
}

/// The part of a `DriverProtocol.swift` that must be identical in both copies.
enum DriverProtocolText {
    /// The text after the leading block of `//` comment lines and blank lines.
    static func declarations(of text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .drop { $0.hasPrefix("//") || $0.allSatisfy(\.isWhitespace) }
            .joined(separator: "\n")
    }
}
