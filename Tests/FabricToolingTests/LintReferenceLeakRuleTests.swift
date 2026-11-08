import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L31 (the reference leak of DESIGN.md principle 19 and 4.4, W14.17): a tracked file under the references
/// folder, a tracked copy of a reference capture under any name, and a tracked file named like a capture of an
/// `index.json` are findings; the same files untracked, and tracked files that are none of these, are not.
@Suite(.scratchDirectory)
struct LintReferenceLeakRuleTests {
    /// The references folder of a case, outside the checked repository as on this Mac.
    static func references() throws -> URL {
        let folder = try Tooling.makeScratchDirectory().appending(path: "design-refs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "slack/shell"), withIntermediateDirectories: true)
        try Data("capture bytes".utf8).write(to: folder.appending(path: "slack/shell/001-window.png"))
        try Data(#"[{"file": "002-named.png", "surface": "shell"}]"#.utf8).write(to: folder.appending(path: "slack/shell/index.json"))
        return folder
    }

    /// A repository whose tracked files are `files`, committed with git's fixed test identity.
    static func repository(_ files: [String: String]) async throws -> LintRoot {
        let root = try LintRoot.make()
        try await root.git(["init", "--quiet"])
        for (path, text) in files {
            try root.write(path, text)
        }
        try await root.git(["add", "--force", "--all"])
        return root
    }

    /// A copy of a capture under another name, a file named like a capture of the index and a forced add under
    /// `.build/design-refs/` are each one finding, in path order; a plain tracked file is none.
    @Test func referenceLeakRuleFlagsCopiesNamesAndTrackedReferences() async throws {
        // Arrange
        let references = try Self.references()
        let root = try await Self.repository([
            "docs/screens/renamed.png": "capture bytes",
            "docs/screens/002-named.png": "other bytes",
            ".build/design-refs/slack/note.txt": "a note",
            "docs/plain.md": "plain text",
        ])

        // Act
        let result = try await root.lint(["--rules", "L31"], environment: ["FABRIC_DESIGN_REFS": references.path(percentEncoded: false)])

        // Assert
        #expect(
            result.standardOutput == """
                L31 .build/design-refs/slack/note.txt:1: a tracked file under .build/design-refs/; reference captures stay outside git (DESIGN.md principle 19)
                L31 docs/screens/002-named.png:1: carries the file name of a reference capture listed in a .build/design-refs index.json (DESIGN.md principle 19)
                L31 docs/screens/renamed.png:1: a copy of a reference capture in .build/design-refs/; never track one (DESIGN.md principle 19)

                """)
        #expect(result.status == 1)
    }

    /// The same files present but untracked are no finding: only what git tracks can leak.
    @Test func referenceLeakRuleIgnoresUntrackedCopies() async throws {
        // Arrange
        let references = try Self.references()
        let root = try await Self.repository(["docs/plain.md": "plain text"])
        try root.write("docs/screens/renamed.png", "capture bytes")
        try root.write("docs/screens/002-named.png", "other bytes")

        // Act
        let result = try await root.lint(["--rules", "L31"], environment: ["FABRIC_DESIGN_REFS": references.path(percentEncoded: false)])

        // Assert
        #expect(result.standardOutput == "")
        #expect(result.status == 0)
    }
}
