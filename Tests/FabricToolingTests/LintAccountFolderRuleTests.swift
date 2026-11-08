import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L30 (account directories; BB 3.1 and 1.7, CR-W13-71): in the production targets every folder creation is a
/// finding named by its function, unless `scripts/allow/L30.txt` lists that function: one level at a time
/// (`withIntermediateDirectories: false`) as well as with the missing parents, and POSIX `mkdir`. Comments, strings, a
/// failure case named `createDirectory` and the test-code targets never are.
@Suite(.scratchDirectory)
struct LintAccountFolderRuleTests {
    /// A file that makes folders with their parents in `stage` (a literal) and in `prepare` (a variable), one level at a
    /// time in `level` (which would make a retired account directory itself again) and through POSIX in `posix`, while
    /// `describe` names a creation only in a comment, a string and a failure's case.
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
        func level(_ directory: URL) throws {
            try FileManager.default.createDirectory(atPath: directory.path, withIntermediateDirectories: false)
        }

        /// Makes one level through POSIX.
        func posix(_ path: String) {
            _ = mkdir(path, 0o700)
        }

        /// Names a creation without making one.
        func describe() -> String {
            // FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let failure = FileSystemFailure(.createDirectory, error: nil)
            _ = failure
            return "createDirectory(at:) mkdir(path)"
        }

        """

    /// The message of every finding after its function's name.
    static let message =
        "can bring a retired accounts/<AccountKey>/ back after the logout wipe; create folders inside an account directory with "
        + "AccountFolder.create, or list a function that creates folders elsewhere in scripts/allow/L30.txt (BB 3.1)"

    /// The same file in a production target, a test-support target, a test-code executable and a test target: only the
    /// production copy has findings, exactly one for each folder creation, each naming its function.
    @Test func everyFolderCreationInProductionCodeIsAFindingOfItsFunction() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricMedia/Staging.swift", Self.folders)
        try root.write("Sources/FabricTestHarness/Scratch.swift", Self.folders)
        try root.write("Sources/FabricHost/Scratch.swift", Self.folders)
        try root.write("Tests/FabricMediaTests/StagingTests.swift", Self.folders)

        // Act
        let result = try await root.lint(["--rules", "L30"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput == """
                L30 Sources/FabricMedia/Staging.swift:5: folder created in stage: \(Self.message)
                L30 Sources/FabricMedia/Staging.swift:10: folder created in prepare: \(Self.message)
                L30 Sources/FabricMedia/Staging.swift:15: folder created in level: \(Self.message)
                L30 Sources/FabricMedia/Staging.swift:20: folder created in posix: \(Self.message)

                """)
    }

    /// An allowlist entry lifts the findings of the function it names and no other, and an entry whose function creates
    /// no folder is itself a finding (stale).
    @Test func anAllowlistEntryLiftsOnlyItsOwnFunction() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricMedia/Staging.swift", Self.folders)
        try root.write(
            "scripts/allow/L30.txt",
            "Sources/FabricMedia/Staging.swift:prepare  # a cache folder outside the data root\n"
                + "Sources/FabricMedia/Staging.swift:level  # the data root\n"
                + "Sources/FabricMedia/Staging.swift:posix  # the temporary folder\n"
                + "Sources/FabricMedia/Staging.swift:describe  # creates nothing\n")

        // Act
        let result = try await root.lint(["--rules", "L30"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput == """
                L30 Sources/FabricMedia/Staging.swift:5: folder created in stage: \(Self.message)
                L30 scripts/allow/L30.txt:4: stale allowlist entry Sources/FabricMedia/Staging.swift:describe: it lifts no finding of L30; delete it

                """)
    }

    /// A type whose allowlisted `makeDirectory` (with a closure inside its body) is followed by folder creations in code
    /// that is no function: a stored property's closure initialiser, a `lazy var`, a property observer, a `deinit` and a
    /// `subscript`, and a protocol requirement without a body before a function that creates one.
    static let afterAllowed = """
        import Foundation

        /// A cache.
        final class Cache {
            /// The allowlisted creation, also inside a closure of its body.
            static func makeDirectory(_ url: URL) throws {
                let make = { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
                try make()
            }

            /// After the allowlisted function, in a stored property's initialiser.
            static let staging: Void = {
                try? FileManager.default.createDirectory(at: URL(filePath: "/a"), withIntermediateDirectories: true)
            }()

            /// In a lazy property's initialiser.
            lazy var spill: Void = { _ = mkdir("/b", 0o700) }()

            /// In an observer of a stored property.
            var folder: URL = URL(filePath: "/c") { didSet { _ = mkdir(folder.path, 0o700) } }

            /// In the deinitialiser.
            deinit { _ = mkdir("/d", 0o700) }

            /// In a subscript.
            subscript(name: String) -> Int { _ = mkdir(name, 0o700); return 0 }
        }

        /// A requirement without a body.
        protocol Folders { func makeDirectory(_ url: URL) throws }

        /// A function after the requirement.
        func prepare(_ url: URL) { _ = mkdir(url.path, 0o700) }

        """

    /// An allowlist entry lifts only creations inside its function's body: creations placed after that function in a
    /// stored property's initialiser, a `lazy var` or an observer belong to no function (`-`), a `deinit` and a
    /// `subscript` are named as such, and a requirement without a body is never credited with the next function's code.
    @Test func aCreationAfterAnAllowlistedFunctionIsNeverCreditedToIt() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricMedia/Cache.swift", Self.afterAllowed)
        try root.write("scripts/allow/L30.txt", "Sources/FabricMedia/Cache.swift:makeDirectory  # the cache folder\n")

        // Act
        let result = try await root.lint(["--rules", "L30"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput == """
                L30 Sources/FabricMedia/Cache.swift:13: folder created in -: \(Self.message)
                L30 Sources/FabricMedia/Cache.swift:17: folder created in -: \(Self.message)
                L30 Sources/FabricMedia/Cache.swift:20: folder created in -: \(Self.message)
                L30 Sources/FabricMedia/Cache.swift:23: folder created in deinit: \(Self.message)
                L30 Sources/FabricMedia/Cache.swift:26: folder created in subscript: \(Self.message)
                L30 Sources/FabricMedia/Cache.swift:33: folder created in prepare: \(Self.message)

                """)
    }
}
