import FabricTestScratchTesting
import Foundation
import Testing

/// Exercises the component rules through the regular lint entry point.
@Suite(.scratchDirectory)
struct ComponentLintTests {
    /// A duplicate legacy width, new literals and a direct fallback painter must each fail.
    @Test func screenLiteralsAndDirectComponentDrawingAreRejected() async throws {
        // Arrange
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "Components", directoryHint: .isDirectory))

        // Act
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L51,L52"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.contains("L51 Sources/FabricUI/Screen.swift:3: visual literal [width:13]"))
        #expect(result.standardOutput.contains("[NSColor.red]"))
        #expect(result.standardOutput.contains("[ofSize:17]"))
        #expect(result.standardOutput.contains("[cornerRadius=8]"))
        #expect(result.standardOutput.contains("L52 Sources/FabricUI/Screen.swift:9: use PersonPicture"))
        #expect(!result.standardOutput.contains("FabricComponents/Picture.swift"))
        #expect(!result.standardOutput.contains("Screen.swift:1:"))
        #expect(!result.standardOutput.contains("[width:90]"))
    }

    /// Replacing the literal and direct drawing with a token and the component makes the same fixture clean.
    @Test func tokenAndComponentCallPassTogether() async throws {
        // Arrange
        let root = try Tooling.copyToScratch(Tooling.lintFixtures.appending(path: "Components", directoryHint: .isDirectory))
        let screen = root.appending(path: "Sources/FabricUI/Screen.swift")
        let code = """
            let size = FabricMetric[.personPicture]
            let icon = PersonPictureView(size: .avatar(size), accessibility: .decorative)
            """

        // Act
        try code.write(to: screen, atomically: true, encoding: .utf8)
        let result = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", root.path(percentEncoded: false), "--rules", "L51,L52"])

        // Assert
        #expect(result.status == 0)
        #expect(result.standardOutput.isEmpty)
    }
}
