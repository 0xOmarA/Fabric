import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The launches of the keychain suite outside the opt-in gate: what every child of `SignedBundle.launch` is
/// given, so the opt-in runs, which build and sign through `scripts/bundle.sh`, leave nothing in the per-user
/// temporary folder. The suite lives in a file of its own because Swift Testing matches `--skip` against test
/// IDs, which carry the source file name, so a file named after the keychain suite would be skipped by the
/// unit suite's `--skip Keychain` and these tests would run only with the owner present.
@Suite(.scratchDirectory)
struct SignedBundleLaunchTests {
    /// A child of `launch` sees a `TMPDIR` that is an existing folder inside the calling test's scratch scope,
    /// never the test process's own temporary folder.
    @Test func launchedChildTemporaryFolderIsInsideTheTestScratchScope() throws {
        // Arrange
        let scope = try TestScratch.folder().path(percentEncoded: false)
        let report = try TestScratch.newFolder(named: "report").appending(path: "tmpdir.txt")

        // Act
        try SignedBundle.launch(
            URL(filePath: "/bin/sh"),
            ["-c", "[ -d \"$TMPDIR\" ] && printf %s \"$TMPDIR\" > \"$0\"", report.path(percentEncoded: false)])
        let folder = try String(contentsOf: report, encoding: .utf8)

        // Assert
        #expect(folder.hasPrefix(scope))
        #expect(URL(filePath: folder).lastPathComponent.hasPrefix("bundle-tmp"))
    }

    /// The tests of this suite run in `scripts/test.sh unit`: no `--skip` pattern of the runner's `UNIT_SKIPS`
    /// matches the ID of a test here (module, suite, function and source file), so the launch probe above is
    /// not left to the opt-in keychain suite.
    @Test func suiteTestsAreNotSkippedByTheUnitSuite() throws {
        // Arrange
        let runner = try String(
            contentsOf: SignedBundle.root.appending(path: "scripts/test.sh"), encoding: .utf8)
        let block = runner.components(separatedBy: "UNIT_SKIPS=(").dropFirst().first?
            .components(separatedBy: ")").first ?? ""
        let words = block.split(whereSeparator: \.isWhitespace).map(String.init)
        let patterns = zip(words, words.dropFirst()).filter { $0.0 == "--skip" }.map(\.1)
        let id = String(describing: try #require(Test.current).id)

        // Act
        let matching = try patterns.filter { pattern in id.contains(try Regex(pattern)) }

        // Assert
        #expect(patterns.contains("Keychain"))
        #expect(id.contains("SignedBundleLaunchTests.swift"))
        #expect(matching == [])
    }
}
