import FabricTestScratchTesting
import Foundation
import Testing

/// What `scripts/test.sh` does before any suite runs: only `all` and `lint` run the lint script (a suite run, a
/// one-test `--filter` run above all, never waits minutes for it), `all` no longer runs the bench, and a run under a
/// whole-suite fault-proxy profile is refused before anything starts.
@Suite(.scratchDirectory)
struct RunnerPreflightTests {
    /// A suite run checks tests, not the sources' rules: `unit`, alone or narrowed to one test, builds and tests
    /// without starting lint.
    @Test(arguments: [["unit"], ["unit", "--", "--filter", "RunnerPreflightTests"]])
    func suiteRunStartsNoLint(arguments: [String]) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: arguments, environment: repository.environment)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.count == 1)
    }

    /// `all` lints in two halves with the run's build folder: every rule but L6 before the build, its per-file rules
    /// on the changed files only (`--changed`; `gate` lints the whole tree), and L6 on the symbol graphs of that build
    /// (the package's `.build/symbolgraphs`) right after it, before any suite; it runs the seven suites (`locale` once
    /// per locale) and leaves the release report out: neither its release build nor `scripts/bench.sh` runs.
    @Test func allRunLintsAllButL6BeforeTheBuildAndL6OnItsGraphsAfterItAndLeavesTheBenchOut() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "build-here").path()
        var root = repository.repositoryRoot.resolvingSymlinksInPath().path(percentEncoded: false)
        if root.hasSuffix("/") { root.removeLast() }

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["all", "--scratch-path", folder], environment: repository.environment)
        let tools = try repository.lines(of: repository.environmentLog).map { String($0.split(separator: "\t").first ?? "") }
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.lintLog) == [
            "\(folder)\t--changed --skip-rules L6",
            "\(folder)\t--rules L6 --symbol-graphs \(root)/.build/symbolgraphs",
        ])
        #expect(Array(tools.prefix(4)) == ["lint", "swift", "swift", "lint"])
        #expect(calls.filter { $0.hasPrefix("test ") }.count == 9)
        #expect(calls.allSatisfy { !$0.contains("report-release") && !$0.contains("Budget") })
        #expect(try repository.lines(of: repository.benchLog).isEmpty)
    }

    /// An L6 finding fails the run like any other lint finding: when only the second lint (`--rules L6` on the graphs
    /// of the build) fails, the run ends with `lint failed (L6)` before any suite's `swift test` starts.
    @Test func allRunFailsBeforeAnySuiteWhenOnlyTheL6LintAfterTheBuildFails() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging(["FAKE_LINT_L6_STATUS": "1"]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["all"], environment: environment)
        let lintCalls = try repository.lines(of: repository.lintLog)
        let tests = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: lint failed (L6)\n"))
        #expect(lintCalls.count == 2)
        #expect(lintCalls.last?.contains("\t--rules L6 --symbol-graphs ") == true)
        #expect(tests.isEmpty)
    }

    /// `lint` runs the lint script alone, in the run's temporary folder with the run's build folder, hands it the
    /// arguments after `--`, and builds nothing.
    @Test func lintRunLintsWithTheRunsBuildFolderAndArgumentsAndBuildsNothing() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "build-here").path()

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["lint", "--scratch-path", folder, "--", "--rules", "L15"],
            environment: repository.environment)
        let tools = try repository.lines(of: repository.environmentLog).map { $0.split(separator: "\t").map(String.init) }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.lintLog) == ["\(folder)\t--rules L15"])
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(tools.map { $0.first ?? "" } == ["lint"])
        #expect(tools.allSatisfy { $0.count == 5 && $0[3] == "present" && $0[4] == "inherited" })
    }

    /// Without a build folder the lint run leaves the build folder to lint's default, as `all` does.
    @Test func lintRunLeavesTheBuildFolderAloneWhenNoScratchPathIsGiven() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["lint"], environment: repository.environment)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try repository.lines(of: repository.lintLog) == ["unset"])
    }

    /// A `--filter` narrows a `swift test` suite; given to `lint` it is refused, not dropped, and nothing runs.
    @Test func lintRunRefusesAFilter() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["lint", "--", "--filter", "L15"], environment: repository.environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: --filter narrows a swift test suite; the lint run takes none"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
    }

    /// A whole suite never runs under one fault-proxy profile any more, so a run whose environment sets
    /// `FABRIC_PROXY_PROFILE` (to a profile, or to nothing) is refused before lint, a build or a dispatch starts.
    @Test(arguments: [
        ProfileRun(suite: "unit", value: "hostile"),
        ProfileRun(suite: "all", value: "spec-minimum"),
        ProfileRun(suite: "integration", value: ""),
        ProfileRun(suite: "report", value: "lazy-everywhere"),
    ])
    func runUnderAProxyProfileIsRefusedBeforeAnythingStarts(run: ProfileRun) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging(["FABRIC_PROXY_PROFILE": run.value]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: [run.suite], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: FABRIC_PROXY_PROFILE is set"))
        #expect(try repository.lines(of: repository.lintLog).isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(try repository.lines(of: repository.benchLog).isEmpty)
    }
}

/// A runner suite started with `FABRIC_PROXY_PROFILE` set to `value`.
struct ProfileRun: Sendable, CustomTestStringConvertible {
    /// The runner's suite argument.
    let suite: String
    /// The variable's value; empty for a variable that is set to nothing.
    let value: String

    /// The suite and the value, so each case is named by what it starts.
    var testDescription: String { "\(suite) under '\(value)'" }
}
