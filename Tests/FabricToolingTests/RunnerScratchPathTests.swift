import Foundation
import Testing

/// `scripts/test.sh` run against a build folder of its own, so parallel verifiers and worktrees never collide on
/// `.build`, and the test selection each suite hands to `swift test`.
struct RunnerScratchPathTests {
    /// A throwaway repository holding the real runner next to stand-ins for everything it calls.
    private struct StandInRepository {
        /// Scratch folder removed by the caller.
        let scratch: URL
        /// The runner under test.
        let runner: URL
        /// One line per `swift` invocation, written by the stand-in compiler driver.
        let swiftLog: URL
        /// One line per lint run, holding the build folder the lint script was given.
        let lintLog: URL
        /// Environment that puts the stand-ins in front of the real tools.
        let environment: [String: String]
    }

    /// Writes an executable script.
    private func writeExecutable(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path())
    }

    /// Builds the throwaway repository: the real `test.sh`, a recording `swift`, and no-op lint, fetch,
    /// tuwunel and Python stand-ins.
    private func makeStandInRepository() throws -> StandInRepository {
        let scratch = try Tooling.makeScratchDirectory()
        let scripts = scratch.appending(path: "repo/scripts", directoryHint: .isDirectory)
        let bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Tooling.script("test.sh"), to: scripts.appending(path: "test.sh"))
        let swiftLog = scratch.appending(path: "swift.log")
        let lintLog = scratch.appending(path: "lint.log")
        try writeExecutable(
            "#!/bin/sh\necho \"${FABRIC_SCRATCH_PATH-unset}\" >> \"$LINT_LOG\"\n",
            to: scripts.appending(path: "lint.sh"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: scripts.appending(path: "fetch-webrtc.sh"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: bin.appending(path: "tuwunel"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: bin.appending(path: "python"))
        try writeExecutable(
            """
            #!/bin/sh
            echo "$*" >> "$SWIFT_LOG"
            case "$*" in *--show-bin-path*) echo /nonexistent/bin ;; esac
            exit 0

            """,
            to: bin.appending(path: "swift"))
        let path = "\(bin.path()):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
        return StandInRepository(
            scratch: scratch, runner: scripts.appending(path: "test.sh"), swiftLog: swiftLog, lintLog: lintLog,
            environment: [
                "PATH": path, "SWIFT_LOG": swiftLog.path(), "LINT_LOG": lintLog.path(),
                "FABRIC_TUWUNEL": bin.appending(path: "tuwunel").path(),
                "FABRIC_PYTHON": bin.appending(path: "python").path(),
            ])
    }

    /// The non-empty lines of a log file.
    private func lines(of url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// The option reaches the build, the bin-path query and the test run alike, and the lint script it runs first.
    @Test func runnerPassesTheScratchPathOptionToEverySwiftCallAndToLint() throws {
        // Arrange
        let repository = try makeStandInRepository()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "build-here").path()

        // Act
        let result = try Tooling.run(
            repository.runner, arguments: ["unit", "--scratch-path", folder], environment: repository.environment)
        let calls = try lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.map { $0.split(separator: " ").prefix(2).joined(separator: " ") } == [
            "build --build-tests", "build --cache-path", "test --skip-build",
        ])
        #expect(calls.allSatisfy { $0.contains("--scratch-path \(folder)") })
        #expect(calls[1].hasSuffix("--show-bin-path"))
        #expect(try lines(of: repository.lintLog) == [folder])
    }

    /// The environment value is the default for the option, so scripts that wrap the runner need no flag.
    @Test func runnerUsesTheScratchPathEnvironmentValueWhenNoOptionIsGiven() throws {
        // Arrange
        let repository = try makeStandInRepository()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "from-environment").path()
        let environment = repository.environment.merging(["FABRIC_SCRATCH_PATH": folder]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let calls = try lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { $0.contains("--scratch-path \(folder)") })
    }

    /// Without the option nothing is added, so the default `.build` folder stays the default.
    @Test func runnerLeavesTheBuildFolderAloneWhenNoScratchPathIsGiven() throws {
        // Arrange
        let repository = try makeStandInRepository()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let calls = try lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { !$0.contains("--scratch-path") })
        #expect(try lines(of: repository.lintLog) == ["unset"])
    }

    /// A copy after `--` would reach `swift test` only and split one run across two build folders.
    @Test func runnerRejectsAScratchPathPlacedAfterTheSeparator() throws {
        // Arrange
        let arguments = ["unit", "--", "--scratch-path", "/tmp/elsewhere"]

        // Act
        let result = try Tooling.run(Tooling.script("test.sh"), arguments: arguments)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: pass --scratch-path before the -- separator"))
    }

    /// Opt-in and long suites are selected by test name, so `unit` (and therefore `all`) must skip those names or a
    /// test of a library test target would run without the owner present, or twice.
    @Test func unitSuiteSkipsEveryTestNamedForAnotherSuite() throws {
        // Arrange
        let repository = try makeStandInRepository()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let owned = [
            "FabricIntegrationTests", "FabricInteropTests", "FabricSystemTests", "FabricUITests", "Keychain",
            "Platform", "Gui", "Long", "Calls", "WireBytes",
        ]

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let testCall = try #require(try lines(of: repository.swiftLog).first { $0.hasPrefix("test ") })
        let words = testCall.split(separator: " ").map(String.init)
        let skipped = words.indices.dropLast().filter { words[$0] == "--skip" }.map { words[$0 + 1] }

        // Assert
        #expect(result.status == 0)
        #expect(skipped == owned)
        #expect(!words.contains("--filter"))
    }
}
