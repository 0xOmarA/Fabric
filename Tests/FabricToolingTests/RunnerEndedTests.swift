import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh` passes a bundle only when its run ended, not merely when its process exited 0
/// (`scripts/lib/run-ended.py`): a test that calls `exit(0)` in its middle, and one that runs AppKit's event loop until
/// the application is told to terminate, end the process with status 0 partway through the run, and each fails the run
/// by name. A test that passes still passes.
///
/// The planted tests are a package of their own in the test's scratch folder, with copies of the script and its checker,
/// built and run there by the real `swift build` and test helper (its own build folder, so no lock of this bundle's
/// folder is involved). The event-loop test asks for no Dock icon and opens no window.
@Suite(.scratchDirectory)
struct RunnerEndedTests {
    /// The planted package's manifest.
    static let manifest = """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "Planted", platforms: [.macOS(.v15)],
            targets: [.testTarget(name: "PlantedTests", path: "Tests/PlantedTests")])

        """

    /// The planted tests.
    static let tests = """
        import AppKit
        import Foundation
        import Testing

        @Test func endsTheProcessInItsMiddle() {
            #expect(1 + 1 == 2)
            exit(0)
        }

        @Test @MainActor func runsTheEventLoopUntilTerminated() {
            let application = NSApplication.shared
            _ = application.setActivationPolicy(.prohibited)
            application.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            application.run()
        }

        @Test func passes() {
            #expect(2 + 2 == 4)
        }

        """

    /// Each planted test that ends its process with status 0 fails the run with the reason and its own name; the test that
    /// passes passes.
    @Test func aProcessThatEndsBeforeItsRunFailsTheRunByName() async throws {
        // Arrange
        let root = try Self.plantedPackage()
        let script = root.appending(path: "scripts/test-target.sh").path(percentEncoded: false)
        let scratch = root.appending(path: ".build", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        var results: [String: ProcessResult] = [:]
        for test in ["endsTheProcessInItsMiddle", "runsTheEventLoopUntilTerminated", "passes"] {
            results[test] = try await Tooling.run(
                URL(filePath: "/bin/bash"), arguments: [script, "PlantedTests", "--scratch-path", scratch, "--", "--filter", "\(test)()"],
                currentDirectory: root)
        }

        // Assert
        for test in ["endsTheProcessInItsMiddle", "runsTheEventLoopUntilTerminated"] {
            let result = try #require(results[test])
            let output = result.standardOutput + result.standardError
            #expect(result.status != 0, "\(test): \(output)")
            #expect(
                output.contains("test-target.sh: PlantedTests: the test process ended before the run finished: 1 tests started and not ended: ")
                    && output.contains("\(test)()"), "\(test): \(output)")
        }
        let passing = try #require(results["passes"])
        #expect(passing.status == 0, "\(passing.standardOutput)\(passing.standardError)")
    }

    /// A folder holding the planted package and copies of the runner script and its checker, in the test's scratch scope.
    static func plantedPackage() throws -> URL {
        let root = try Tooling.makeScratchDirectory().appending(path: "planted", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "scripts/lib", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "Tests/PlantedTests", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.copyItem(at: Tooling.script("test-target.sh"), to: root.appending(path: "scripts/test-target.sh"))
        try files.copyItem(at: Tooling.script("lib/run-ended.py"), to: root.appending(path: "scripts/lib/run-ended.py"))
        try manifest.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        try tests.write(to: root.appending(path: "Tests/PlantedTests/Planted.swift"), atomically: true, encoding: .utf8)
        return root
    }
}
