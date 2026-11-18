import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh` runs one filter over several targets, as the lead's merge check runs it: a target in which
/// the filter selects no test is no failure when another target ran the suites it names, and a filter that selects no
/// test in any of them exits 69 (Swift Testing's status for that). A process that exits 69 after starting a test is no
/// empty selection and fails the run by name.
///
/// The planted tests are a package of their own in the test's scratch folder with two test targets, with copies of the
/// script and its checkers, built and run there by the real `swift build` and test helper (its own build folder, as in
/// ``RunnerEndedTests``).
@Suite(.scratchDirectory)
struct RunnerEmptyFilterTests {
    /// The planted package's manifest.
    static let manifest = """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "PlantedTwo", platforms: [.macOS(.v15)],
            targets: [
                .testTarget(name: "AlphaTests", path: "Tests/AlphaTests"),
                .testTarget(name: "BetaTests", path: "Tests/BetaTests"),
            ])

        """

    /// The first target's tests: one that passes, one that ends its process with status 69 after it started.
    static let alpha = """
        import Foundation
        import Testing

        @Test func alphaPasses() {
            #expect(Bool(true))
        }

        @Test func exitsWithNoTestsStatus() {
            exit(69)
        }

        """

    /// The second target's test, which passes.
    static let beta = """
        import Testing

        @Test func betaPasses() {
            #expect(Bool(true))
        }

        """

    /// One filter over both targets: matched in one, in none, and by a test that exits 69.
    @Test func aTargetTheFilterLeavesEmptyFailsOnlyWhenNoTargetRanATest() async throws {
        // Arrange
        let root = try Self.plantedPackage()
        let script = root.appending(path: "scripts/test-target.sh").path(percentEncoded: false)
        let scratch = root.appending(path: ".build", directoryHint: .isDirectory).path(percentEncoded: false)
        func run(_ filter: String) async throws -> (status: Int32, output: String) {
            let result = try await Tooling.run(
                URL(filePath: "/bin/bash"), arguments: [script, "AlphaTests", "BetaTests", "--scratch-path", scratch, "--", "--filter", filter],
                currentDirectory: root)
            return (result.status, result.standardOutput + result.standardError)
        }

        // Act
        let inOne = try await run("alphaPasses")
        let inNone = try await run("noTestHasThisName")
        let exitsAfterStarting = try await run("exitsWithNoTestsStatus")

        // Assert
        #expect(inOne.status == 0, "\(inOne.output)")
        #expect(inOne.output.contains("test-target.sh: BetaTests has no test that the arguments select"), "\(inOne.output)")
        #expect(inOne.output.contains("Test run with 1 test"), "\(inOne.output)")
        #expect(inNone.status == 69, "\(inNone.output)")
        #expect(inNone.output.contains("test-target.sh: no bundle ran a test"), "\(inNone.output)")
        #expect(exitsAfterStarting.status == 1, "\(exitsAfterStarting.output)")
        #expect(
            exitsAfterStarting.output.contains("test-target.sh: AlphaTests: the test process exited 69 (no test selected), but 1 tests started: ")
                && exitsAfterStarting.output.contains("exitsWithNoTestsStatus()"), "\(exitsAfterStarting.output)")
        #expect(exitsAfterStarting.output.contains("test-target.sh: failed: AlphaTests"), "\(exitsAfterStarting.output)")
    }

    /// A folder holding the planted package and copies of the runner script and its checkers, in the test's scratch scope.
    static func plantedPackage() throws -> URL {
        let root = try Tooling.makeScratchDirectory().appending(path: "planted-two", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "scripts/lib", directoryHint: .isDirectory), withIntermediateDirectories: true)
        for target in ["AlphaTests", "BetaTests"] {
            try files.createDirectory(at: root.appending(path: "Tests/\(target)", directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
        try files.copyItem(at: Tooling.script("test-target.sh"), to: root.appending(path: "scripts/test-target.sh"))
        try files.copyItem(at: Tooling.script("lib/run-ended.py"), to: root.appending(path: "scripts/lib/run-ended.py"))
        try files.copyItem(at: Tooling.script("lib/stall-stop.py"), to: root.appending(path: "scripts/lib/stall-stop.py"))
        try manifest.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        try alpha.write(to: root.appending(path: "Tests/AlphaTests/Alpha.swift"), atomically: true, encoding: .utf8)
        try beta.write(to: root.appending(path: "Tests/BetaTests/Beta.swift"), atomically: true, encoding: .utf8)
        return root
    }
}
