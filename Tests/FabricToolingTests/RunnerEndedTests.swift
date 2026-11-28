import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh` passes a bundle only when its run ended, not merely when its process exited 0
/// (`scripts/lib/run-ended.py`): a test that calls `exit(0)` in its middle, and one that runs AppKit's event loop until
/// the application is told to terminate, end the process with status 0 partway through the run, and each fails the run
/// by name. A test that passes still passes.
///
/// It also stops a bundle in which no test ends (`scripts/lib/stall-stop.py`), on the verdict the test process's stall
/// watch prints (FabricTestScratchTesting `StallWatch`) or, without one, at the stall bound: a parked test fails the run
/// by name, a starved one is stopped and reported first as starved with exit status 75, and a test that waits silently
/// fails at the bound. The planted package has no stall watch, so its stalling tests print the watch's two lines
/// themselves, then wait for good. Only the silent one runs with a bound of 5 s (`FABRIC_TARGET_STALL_SECONDS`): every
/// other case ends by its process's exit or by its stall report, which the runner acts on at once, so a planted process
/// that starts slowly on a loaded Mac is never stopped by the bound before its test ran (UNSTABLE 2026-11-28 05:32).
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

        func stall(_ verdict: String, _ name: String) {
            FileHandle.standardError.write(Data("test process stall: \\(verdict): planted\\n".utf8))
            FileHandle.standardError.write(Data("test process stall: 1 test started and not ended: PlantedTests.\\(name)()\\n".utf8))
        }

        @Test func reportsParked() {
            stall("parked", "reportsParked")
            DispatchSemaphore(value: 0).wait()
        }

        @Test func reportsStarved() {
            stall("starved", "reportsStarved")
            DispatchSemaphore(value: 0).wait()
        }

        @Test func waitsSilently() {
            DispatchSemaphore(value: 0).wait()
        }

        """

    /// Each planted test that ends its process with status 0 fails the run with the reason and its own name; the test that
    /// passes passes. Each stalled one is stopped: parked fails the run by name, starved exits 75 and says so first, and the
    /// silent one fails at the bound (whether its process had written its test's start by then depends on the Mac's load, so
    /// only the stop is asserted for it; the exit cases and the parked one are named).
    @Test func aProcessThatEndsBeforeItsRunFailsTheRunByName() async throws {
        // Arrange
        let root = try Self.plantedPackage()
        let script = root.appending(path: "scripts/test-target.sh").path(percentEncoded: false)
        let scratch = root.appending(path: ".build", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        var results: [String: ProcessResult] = [:]
        for test in ["endsTheProcessInItsMiddle", "runsTheEventLoopUntilTerminated", "passes", "reportsParked", "reportsStarved", "waitsSilently"] {
            let bound = ["FABRIC_TARGET_STALL_SECONDS": test == "waitsSilently" ? "5" : "300"]
            results[test] = try await Tooling.run(
                URL(filePath: "/bin/bash"), arguments: [script, "PlantedTests", "--scratch-path", scratch, "--", "--filter", "\(test)()"],
                environment: bound, currentDirectory: root)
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
        let parked = try #require(results["reportsParked"])
        let parkedOutput = parked.standardOutput + parked.standardError
        #expect(parked.status == 1, "\(parkedOutput)")
        #expect(parkedOutput.contains("test-target.sh: PlantedTests: stopped on the test process's stall report (test process stall: parked: planted); "
            + "test process stall: 1 test started and not ended: PlantedTests.reportsParked()"), "\(parkedOutput)")
        let starved = try #require(results["reportsStarved"])
        let starvedOutput = starved.standardOutput + starved.standardError
        #expect(starved.status == 75, "\(starvedOutput)")
        #expect(starvedOutput.contains("test-target.sh: PlantedTests: STARVED, NOT A TEST FAILURE: ") && starvedOutput.contains("PlantedTests.reportsStarved()"), "\(starvedOutput)")
        let silent = try #require(results["waitsSilently"])
        let silentOutput = silent.standardOutput + silent.standardError
        #expect(silent.status == 1, "\(silentOutput)")
        #expect(silentOutput.contains("test-target.sh: PlantedTests: stopped: no test ended for 5 s and the process printed no stall report; "), "\(silentOutput)")
    }

    /// A folder holding the planted package and copies of the runner script and its checker, in the test's scratch scope.
    static func plantedPackage() throws -> URL {
        let root = try Tooling.makeScratchDirectory().appending(path: "planted", directoryHint: .isDirectory)
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "scripts/lib", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appending(path: "Tests/PlantedTests", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.copyItem(at: Tooling.script("test-target.sh"), to: root.appending(path: "scripts/test-target.sh"))
        try files.copyItem(at: Tooling.script("lib/run-ended.py"), to: root.appending(path: "scripts/lib/run-ended.py"))
        try files.copyItem(at: Tooling.script("lib/stall-stop.py"), to: root.appending(path: "scripts/lib/stall-stop.py"))
        try manifest.write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)
        try tests.write(to: root.appending(path: "Tests/PlantedTests/Planted.swift"), atomically: true, encoding: .utf8)
        return root
    }
}
