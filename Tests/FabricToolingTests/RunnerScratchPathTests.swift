import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh` run against a build folder of its own, so parallel verifiers and worktrees never collide on
/// `.build`, and the test selection each suite hands to `swift test`.
@Suite(.scratchDirectory)
struct RunnerScratchPathTests {
    /// The option reaches the build, the bin-path query and the test run alike, and the lint script it runs first.
    @Test func runnerPassesTheScratchPathOptionToEverySwiftCallAndToLint() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "build-here").path()

        // Act
        let result = try Tooling.run(
            repository.runner, arguments: ["unit", "--scratch-path", folder], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.map { $0.split(separator: " ").prefix(2).joined(separator: " ") } == [
            "build --build-tests", "build --cache-path", "test --skip-build",
        ])
        #expect(calls.allSatisfy { $0.contains("--scratch-path \(folder)") })
        #expect(calls[1].hasSuffix("--show-bin-path"))
        #expect(try repository.lines(of: repository.lintLog) == [folder])
    }

    /// The environment value is the default for the option, so scripts that wrap the runner need no flag.
    @Test func runnerUsesTheScratchPathEnvironmentValueWhenNoOptionIsGiven() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "from-environment").path()
        let environment = repository.environment.merging(["FABRIC_SCRATCH_PATH": folder]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { $0.contains("--scratch-path \(folder)") })
    }

    /// Without the option nothing is added, so the default `.build` folder stays the default.
    @Test func runnerLeavesTheBuildFolderAloneWhenNoScratchPathIsGiven() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { !$0.contains("--scratch-path") })
        #expect(try repository.lines(of: repository.lintLog) == ["unset"])
    }

    /// A copy after `--` would reach `swift test` only and split one run across two build folders.
    @Test func runnerRejectsAScratchPathPlacedAfterTheSeparator() throws {
        // Arrange
        let arguments = ["unit", "--", "--scratch-path", ".build/elsewhere"]

        // Act
        let result = try Tooling.run(Tooling.script("test.sh"), arguments: arguments)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: pass --scratch-path before the -- separator"))
    }

    /// Opt-in, long and wall-clock budget suites are selected by test name, so `unit` (and therefore `all`) must skip
    /// those names or a test of a library test target would run without the owner present, twice, or on a loaded
    /// machine that fails its budget.
    @Test func unitSuiteSkipsEveryTestNamedForAnotherSuite() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let owned = [
            "FabricIntegrationTests", "FabricInteropTests", "FabricSystemTests", "FabricUITests", "Keychain",
            "Platform", "Gui", "Long", "Calls", "WireBytes", "Budget",
        ]

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let testCall = try #require(try repository.lines(of: repository.swiftLog).first { $0.hasPrefix("test ") })
        let words = testCall.split(separator: " ").map(String.init)
        let skipped = words.indices.dropLast().filter { words[$0] == "--skip" }.map { words[$0 + 1] }

        // Assert
        #expect(result.status == 0)
        #expect(skipped == owned)
        #expect(!words.contains("--filter"))
    }
}
