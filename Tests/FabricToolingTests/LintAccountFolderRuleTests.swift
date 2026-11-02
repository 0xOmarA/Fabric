import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L30 (account directories; BB 3.1 and 1.7, CR-W13-71): in the production targets a folder creation that may make
/// the missing folders above it is a finding named by its function, unless `scripts/allow/L30.txt` lists that function;
/// one level at a time (`withIntermediateDirectories: false`), comments, strings and the test-code targets never are.
@Suite(.scratchDirectory)
struct LintAccountFolderRuleTests {
    /// A file that makes folders with their parents in `stage` (a literal) and in `prepare` (a variable), and one level at
    /// a time in `level`, where only a comment and a string name the argument.
    static let folders = """
        import Foundation

        /// Stages.
        func stage(_ staging: URL) throws {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        }

        /// Prepares.
        func prepare(_ folder: URL, parents: Bool) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: parents)
        }

        /// Makes one level.
        func level(_ folder: URL) throws {
            // withIntermediateDirectories: true
            let note = "withIntermediateDirectories: true"
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            _ = note
        }

        """

    /// The message of every finding after its function's name.
    static let message =
        "can bring a retired accounts/<AccountKey>/ back after the logout wipe; create folders inside an account directory with "
        + "AccountFolder.create, or list a function that creates folders elsewhere in scripts/allow/L30.txt (BB 3.1)"

    /// The same file in a production target, a test-support target, a test-code executable and a test target: only the
    /// production copy has findings, exactly one for each creation that may make parents, each naming its function.
    @Test func everyFolderCreationWithParentsInProductionCodeIsAFindingOfItsFunction() throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricMedia/Staging.swift", Self.folders)
        try root.write("Sources/FabricTestHarness/Scratch.swift", Self.folders)
        try root.write("Sources/FabricHost/Scratch.swift", Self.folders)
        try root.write("Tests/FabricMediaTests/StagingTests.swift", Self.folders)

        // Act
        let result = try root.lint(["--rules", "L30"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput == """
                L30 Sources/FabricMedia/Staging.swift:5: folder created with its missing parents in stage: \(Self.message)
                L30 Sources/FabricMedia/Staging.swift:10: folder created with its missing parents in prepare: \(Self.message)

                """)
    }

    /// An allowlist entry lifts the findings of the function it names and no other, and an entry whose function creates
    /// nothing with its parents is itself a finding (stale).
    @Test func anAllowlistEntryLiftsOnlyItsOwnFunction() throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricMedia/Staging.swift", Self.folders)
        try root.write(
            "scripts/allow/L30.txt",
            "Sources/FabricMedia/Staging.swift:prepare  # a cache folder outside the data root\n"
                + "Sources/FabricMedia/Staging.swift:level  # creates one level only\n")

        // Act
        let result = try root.lint(["--rules", "L30"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput == """
                L30 Sources/FabricMedia/Staging.swift:5: folder created with its missing parents in stage: \(Self.message)
                L30 scripts/allow/L30.txt:2: stale allowlist entry Sources/FabricMedia/Staging.swift:level: it lifts no finding of L30; delete it

                """)
    }
}
