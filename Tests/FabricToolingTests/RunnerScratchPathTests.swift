import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh` run against a build folder of its own, so parallel verifiers and worktrees never collide on
/// `.build`, and the test selection each suite hands to `swift test`.
@Suite(.scratchDirectory)
struct RunnerScratchPathTests {
    /// The option reaches the build, the bin-path query and the test run alike (the lint runs that take it too are
    /// checked in ``RunnerPreflightTests``).
    @Test func runnerPassesTheScratchPathOptionToEverySwiftCall() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "build-here").path()

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["unit", "--scratch-path", folder], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.map { $0.split(separator: " ").prefix(2).joined(separator: " ") } == [
            "build --build-tests", "build --cache-path", "test --skip-build",
        ])
        #expect(calls.allSatisfy { $0.contains("--scratch-path \(folder)") })
        #expect(calls[1].hasSuffix("--show-bin-path"))
    }

    /// The environment value is the default for the option, so scripts that wrap the runner need no flag.
    @Test func runnerUsesTheScratchPathEnvironmentValueWhenNoOptionIsGiven() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let folder = repository.scratch.appending(path: "from-environment").path()
        let environment = repository.environment.merging(["FABRIC_SCRATCH_PATH": folder]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { $0.contains("--scratch-path \(folder)") })
    }

    /// Without the option nothing is added, so the default `.build` folder stays the default.
    @Test func runnerLeavesTheBuildFolderAloneWhenNoScratchPathIsGiven() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog)

        // Assert
        #expect(result.status == 0)
        #expect(calls.count == 3)
        #expect(calls.allSatisfy { !$0.contains("--scratch-path") })
    }

    /// A copy after `--` would reach `swift test` only and split one run across two build folders.
    @Test func runnerRejectsAScratchPathPlacedAfterTheSeparator() async throws {
        // Arrange
        let arguments = ["unit", "--", "--scratch-path", ".build/elsewhere"]

        // Act
        let result = try await Tooling.run(Tooling.script("test.sh"), arguments: arguments)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: pass --scratch-path before the -- separator"))
    }

    /// The report suites measure a release build, so `report` builds the tests in release with testing enabled (test
    /// targets use `@testable import`) in the build folder's `report-release` subfolder, never builds debug, runs
    /// exactly the `.reportRun` suites of Tests/ from that build one at a time with `FABRIC_REPORT=1`, the report folder
    /// and the release FabricHost, and hands that folder and the arguments after `--` to `bench.sh --report`. A suite
    /// merely named for a report and a fixture's report suite stay out.
    @Test func reportRunsTheReportSuitesFromATestableReleaseBuildThenTheBenchReport() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try ReportSuiteFiles.write(into: repository.repositoryRoot)
        let folder = repository.scratch.appending(path: "build-here").path()
        let release = "-c release -Xswiftc -enable-testing --scratch-path \(folder)/report-release"

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["report", "--scratch-path", folder, "--", "--commit-milestone", "m1"],
            environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog)
        let variables = try repository.lines(of: repository.reportEnvironmentLog).map { $0.components(separatedBy: "\t") }
        let bench = try repository.lines(of: repository.benchLog)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(calls.count == 3, "\(calls)")
        #expect(variables.count == 1)
        #expect(calls.first?.hasPrefix("build --build-tests ") == true, "\(calls)")
        #expect(calls.first?.hasSuffix(release) == true, "\(calls)")
        #expect(calls.dropFirst().first?.hasSuffix("\(release) --show-bin-path") == true, "\(calls)")
        #expect(calls.last?.hasPrefix("test --skip-build ") == true, "\(calls)")
        #expect(calls.last?.contains("\(release) --no-parallel "
            + "--filter ^FabricAlphaTests\\.AlphaReportTests(/|$) --filter ^FabricBetaTests\\.BetaGuiReportTests(/|$) "
            + "--event-stream-output-path ") == true, "\(calls)")
        let given = variables.first ?? []
        let figures = try #require(given.first { $0.hasPrefix("FABRIC_REPORT_DIR=") }?.dropFirst("FABRIC_REPORT_DIR=".count))
        #expect(given.contains("FABRIC_REPORT=1"))
        #expect(given.contains { $0.hasSuffix("=/nonexistent/bin/FabricHost") })
        #expect(!given.contains { $0.hasPrefix("FABRIC_OPT_IN_SUITE=") })
        #expect(figures.hasSuffix("/report-figures"))
        #expect(bench == ["--report --include \(figures) --commit-milestone m1"])
    }

    /// A `--filter` after `--` narrows the report suites like any suite's (ANDed with each report suite's pattern) and
    /// stays out of bench.sh's arguments; `--opt-in` adds the gui suite's report suites (FABRIC_OPT_IN_SUITE=gui). Its
    /// name avoids the word the unit suite skips opt-in tests by, so `unit` runs it.
    @Test func reportFilterNarrowsTheReportSuitesAndOptInAddsTheOwnerAttendedOnes() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try ReportSuiteFiles.write(into: repository.repositoryRoot)

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["report", "--opt-in", "--", "--filter", "Gui", "--runs", "2"], environment: repository.environment)
        let test = try #require(try repository.lines(of: repository.swiftLog).last)
        let variables = try repository.lines(of: repository.reportEnvironmentLog).map { $0.components(separatedBy: "\t") }
        let bench = try repository.lines(of: repository.benchLog)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(test.contains(
            "--no-parallel --filter ^(?=.*(?:^FabricAlphaTests\\.AlphaReportTests(/|$)))(?=.*(?:Gui)) "
                + "--filter ^(?=.*(?:^FabricBetaTests\\.BetaGuiReportTests(/|$)))(?=.*(?:Gui)) --event-stream-output-path "), "\(test)")
        #expect(variables.map { $0.filter { $0.hasPrefix("FABRIC_OPT_IN_SUITE=") } } == [["FABRIC_OPT_IN_SUITE=gui"]])
        #expect(bench.count == 1)
        #expect(bench.first?.hasSuffix(" --runs 2") == true)
        #expect(bench.first?.contains("Gui") == false)
    }

    /// A report run whose `swift test` exits 0 with a run that never ended (a report suite started and the process
    /// ended partway, as one that calls `exit(0)` does) fails, naming the test.
    @Test func reportRunWhoseProcessEndedBeforeTheRunFinishedFails() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try ReportSuiteFiles.write(into: repository.repositoryRoot)
        let stream = repository.scratch.appending(path: "cut-report-stream.jsonl")
        try [
            #"{"kind":"event","payload":{"instant":{"absolute":1},"kind":"runStarted","messages":[]},"version":"6.4.0"}"#,
            #"{"kind":"event","payload":{"instant":{"absolute":2},"kind":"testStarted","messages":[],"testID":"FabricAlphaTests.AlphaReportTests/figure()/AlphaReportTests.swift:3:5"},"version":"6.4.0"}"#,
        ].joined(separator: "\n").appending("\n").write(to: stream, atomically: true, encoding: .utf8)

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["report"],
            environment: repository.environment.merging(["FAKE_SWIFT_SERIAL_EVENTS": stream.path(percentEncoded: false)]) { _, new in new })

        // Assert
        #expect(result.status != 0, "\(result.standardError)")
        #expect(result.standardError.contains(
            "test.sh: report: the test process ended before the run finished: 1 tests started and not ended: "
                + "FabricAlphaTests.AlphaReportTests/figure(); the run started and never ended (no runEnded event)"), "\(result.standardError)")
    }

    /// Without a `.reportRun` suite under Tests/ the report run fails before it builds, naming why, and bench.sh
    /// never runs: a report without its suites' figures would look complete.
    @Test func reportWithoutAnyReportSuiteFailsBeforeItBuilds() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["report"], environment: repository.environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: no report suite (.reportRun) under Tests/"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(try repository.lines(of: repository.benchLog).isEmpty)
    }

    /// Opt-in suites and the calls and wire-bytes suites are selected by test name, so `unit` (and therefore `all`)
    /// must skip those names or a test of a library test target would run without the owner present or twice; the
    /// app role's tests run in `ui` and the capability tests in `integration`, so `unit` skips their targets too. No name is
    /// skipped for a wall-clock budget.
    @Test func unitSuiteSkipsEveryTestNamedForAnotherSuite() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let owned = [
            "FabricIntegrationTests", "FabricCapabilityTests", "FabricInteropTests", "FabricSystemTests", "FabricUITests",
            "FabricDesignTests", "FabricAppRoleTests", "Keychain", "FabricPlatformChecks", "Gui", "CallsTests(/|$)", "WireBytes",
        ]

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["unit"], environment: repository.environment)
        let testCall = try #require(try repository.lines(of: repository.swiftLog).first { $0.hasPrefix("test ") })
        let words = testCall.split(separator: " ").map(String.init)
        let skipped = words.indices.dropLast().filter { words[$0] == "--skip" }.map { words[$0 + 1] }

        // Assert
        #expect(result.status == 0)
        #expect(skipped == owned)
        #expect(!words.contains("--filter"))
    }
}

/// Report suite files for a throwaway repository: two `.reportRun` suites (one of them a gui suite's), a suite merely
/// named for a report, a suite whose comment names the trait it does not carry, and a fixture's report suite, which
/// the report run must leave out.
enum ReportSuiteFiles {
    /// Writes the files under `root`'s Tests folder.
    static func write(into root: URL) throws {
        let files = [
            "Tests/FabricAlphaTests/AlphaReportTests.swift": "@Suite(.serialized, .reportRun)\nstruct AlphaReportTests {}\n",
            "Tests/FabricBetaTests/Gui/BetaGuiReportTests.swift": "@Suite(.enabled(if: GuiSuite.isOptedIn), .reportRun)\nstruct BetaGuiReportTests {}\n",
            "Tests/FabricAlphaTests/WhoIsReportTests.swift": "@Suite struct WhoIsReportTests {}\n",
            "Tests/FabricAlphaTests/NoteReportTests.swift": "/// No `.reportRun` trait: an opt-in suite.\n@Suite struct NoteReportTests {}\n",
            "Tests/FabricAlphaTests/Fixtures/OldReportTests.swift": "@Suite(.reportRun) struct OldReportTests {}\n",
        ]
        for (path, text) in files {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
