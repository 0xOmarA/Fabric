import FabricTestScratchTesting
import Foundation
import Testing

/// The runner's one rerun of a starved call (`starved_rerun`, scripts/lib/starved-rerun.py): a call the watchdog
/// stopped while its test process starved (the stall watch's verdict file says `starved`: threads could run and the
/// machine's load reached its processors) is no test failure. The runner says so, waits until the load is below the
/// processors (at most FABRIC_STARVED_WAIT_SECONDS), runs only the call's unfinished tests once more, and the report
/// judges them by that rerun, whose verdict is final. Any other verdict stays a hang.
///
/// The stand-in `swift` of ``RunnerStandIns`` starves as many times as its count says (`FAKE_SWIFT_STARVES`): it
/// writes the verdict file and hangs as ``HangingSwift`` makes it, leaving the Alpha bundle cut off after `crashes()`
/// started; after that it is an ordinary `swift test` whose stream is the recorded Alpha bundle. The load comes from a
/// stand-in (`FABRIC_LOAD`) and every pause is recorded (`FABRIC_SLEEP`), so no test reads the Mac's load or waits on a
/// clock.
@Suite(.scratchDirectory)
struct RunnerStarvedRerunTests {
    /// The Alpha bundle's tests the stopped call did not finish: four cut off, two never started.
    static let unfinished = [
        "RecorderAlphaTests.OutcomeTests/cases(value:)", "RecorderAlphaTests.OutcomeTests/crashes()",
        "RecorderAlphaTests.OutcomeTests/fails()", "RecorderAlphaTests.OutcomeTests/knownIssue()",
        "RecorderAlphaTests.OutcomeTests/skipped()", "RecorderAlphaTests.SharedNameTests/same()",
    ]

    /// A starved call says so, waits while the load is at or above the processors (two readings of 15 s here), then
    /// runs exactly its unfinished tests once more as `unit-rerun`, with the rerun's own stream and xUnit report and
    /// none of the call's own selection; the report's first line says STARVED, the call's unfinished tests are no hang,
    /// the rerun judges them (`fails()` fails, `crashes()` passes) and the tests that ended before the stall keep their
    /// outcome.
    @Test func aStarvedCallRunsItsUnfinishedTestsOnceMoreOnceTheLoadAllowsAndTheRerunJudgesThem() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let starving = try await StarvingSwift(in: repository, starves: 1, loads: ["300.5 16", "212.0 16", "8.2 16"])

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: starving.environment)
        let said = run.standardOutput + run.standardError
        let report = try StarvedReport.latest(in: repository)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let pauses = try repository.lines(of: repository.sleepLog)

        // Assert
        #expect(calls.count == 2)
        #expect(Self.filters(of: calls.last ?? "") == Self.unfinished.map(Self.escaped))
        #expect(calls.last?.contains("events-unit-rerun.jsonl") == true && calls.last?.contains("xunit-unit-rerun.xml") == true)
        #expect(pauses.filter { $0 == "15" }.count == 2)
        #expect(said.contains("test.sh: STARVED, NOT A TEST FAILURE: unit stopped while the Mac had no processor to give it"))
        #expect(said.contains("the load is 8.2 on 16 processors after 30 s; running the starved tests again"))
        #expect(report.firstLine.hasPrefix("STARVED, NOT A TEST FAILURE: unit stopped while the Mac had no processor to give it"))
        #expect(report.outcome("unit", "RecorderAlphaTests.OutcomeTests/fails()") == "ran again in unit-rerun")
        #expect(report.outcome("unit-rerun", "RecorderAlphaTests.OutcomeTests/fails()") == "failed")
        #expect(report.outcome("unit-rerun", "RecorderAlphaTests.OutcomeTests/crashes()") == "passed")
        #expect(report.outcome("unit", "RecorderBetaTests.SharedNameTests/same()") == "passed")
        #expect(!report.failures.contains { $0.contains("HANG") || $0.hasPrefix("UNFINISHED") || $0.hasPrefix("unit: ") }, "\(report.failures)")
        #expect(report.failures.contains { $0.hasPrefix("FAILED RecorderAlphaTests.OutcomeTests/fails() (unit-rerun)") })
        #expect(run.status == 1)
    }

    /// A rerun that starves too is not run a third time: after waiting out FABRIC_STARVED_WAIT_SECONDS with the load
    /// still high it runs anyway, starves, and the run fails saying the one rerun starved and its tests are not judged.
    @Test func aRerunThatStarvesAgainIsNotRunAThirdTimeAndFailsTheRun() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let starving = try await StarvingSwift(in: repository, starves: 2, loads: ["300.5 16"], waitSeconds: 30)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: starving.environment)
        let said = run.standardOutput + run.standardError
        let report = try StarvedReport.latest(in: repository)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let pauses = try repository.lines(of: repository.sleepLog)

        // Assert
        #expect(calls.count == 2)
        #expect(pauses.filter { $0 == "15" }.count == 2)
        #expect(said.contains("the load is still 300.5 on 16 processors after 30 s; running the starved tests again anyway"))
        #expect(said.contains("test.sh: STARVED again: unit-rerun"))
        #expect(report.failures.contains { $0.hasPrefix("unit-rerun: STARVED again: no test ended for 86400 s") }, "\(report.failures)")
        #expect(report.markdown.contains("STARVED, NOT A TEST FAILURE: unit-rerun stopped while the Mac had no processor to give it"))
        #expect(report.markdown.contains("it was the one rerun, so its unfinished tests are not judged and the run fails."))
        #expect(run.status == 1)
    }

    /// A call stopped while busy, parked or slow is a hang as before: nothing runs again and the run fails with it.
    @Test(arguments: ["busy", "parked", "slow"])
    func aCallStoppedForAnyOtherVerdictStaysAHangAndRunsNoMore(verdict: String) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let stalled = try await StarvingSwift(in: repository, starves: 1, loads: ["8.2 16"], verdict: verdict)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: stalled.environment)
        let said = run.standardOutput + run.standardError
        let report = try StarvedReport.latest(in: repository)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }

        // Assert
        #expect(calls.count == 1)
        #expect(!said.contains("STARVED"))
        #expect(report.failures.contains { $0.hasPrefix("unit: HANG: no test ended for 86400 s") })
        #expect(report.outcome("unit", "RecorderAlphaTests.OutcomeTests/fails()") == "unfinished")
        #expect(run.status == 1)
    }

    /// A rerun whose stream has no record of a test it was to judge fails the run naming each such test, so no
    /// starved test goes unjudged.
    @Test func aRerunThatLeavesAStarvedTestUnjudgedFailsTheRunNamingIt() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let starving = try await StarvingSwift(in: repository, starves: 1, loads: ["8.2 16"], rerunBundle: "RecorderBetaTests")

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: starving.environment)
        let report = try StarvedReport.latest(in: repository)

        // Assert
        #expect(report.failures.filter { $0.hasPrefix("UNJUDGED ") }.sorted() == Self.unfinished.map {
            "UNJUDGED \($0) (unit): starved, and its rerun unit-rerun has no record of it"
        })
        #expect(run.status == 1)
    }

    /// The `--filter` patterns of a logged `swift` call, in order.
    static func filters(of call: String) -> [String] {
        let words = call.split(separator: " ").map(String.init)
        return zip(words, words.dropFirst()).filter { $0.0 == "--filter" }.map(\.1)
    }

    /// `id` as a regular expression that matches it alone, as Python's `re.escape` writes it.
    static func escaped(_ id: String) -> String {
        id.replacing(".", with: "\\.").replacing("(", with: "\\(").replacing(")", with: "\\)")
    }
}

/// A stand-in `swift test` that the machine starves `starves` times (``HangingSwift`` underneath, honouring SIGTERM),
/// then reruns over the recorded stream of one bundle, on a machine whose load the stand-in `FABRIC_LOAD` reads from
/// `loads`, one reading a call, the last repeated.
struct StarvingSwift {
    /// The runner's environment.
    let environment: [String: String]

    /// Writes the count, the loads, their reader and the rerun's stream into the repository's scratch folder.
    init(
        in repository: RunnerStandIns, starves: Int, loads: [String], verdict: String = "starved", waitSeconds: Int? = nil,
        rerunBundle: String = "RecorderAlphaTests"
    ) async throws {
        let hang = try await HangingSwift(in: repository, mode: "honouring-term")
        let count = repository.scratch.appending(path: "starves.txt")
        try "\(starves)\n".write(to: count, atomically: true, encoding: .utf8)
        let readings = repository.scratch.appending(path: "loads.txt")
        try (loads.joined(separator: "\n") + "\n").write(to: readings, atomically: true, encoding: .utf8)
        let reader = repository.scratch.appending(path: "bin/load")
        try """
            #!/bin/bash
            line="$(head -n 1 "$LOADS")"
            rest="$(tail -n +2 "$LOADS")"
            [[ -n "$rest" ]] && printf '%s\\n' "$rest" > "$LOADS"
            echo "$line"

            """.write(to: reader, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: reader.path(percentEncoded: false))
        let rerun = repository.scratch.appending(path: "rerun-events.jsonl")
        try EventStream.recorded("recorded-parallel").onlyBundle(of: rerunBundle).write(to: rerun)
        var environment = hang.environment.merging([
            "FAKE_SWIFT_STARVES": count.path(percentEncoded: false), "FAKE_SWIFT_VERDICT": verdict,
            "FAKE_SWIFT_RERUN_EVENTS": rerun.path(percentEncoded: false), "FABRIC_LOAD": reader.path(percentEncoded: false),
            "LOADS": readings.path(percentEncoded: false),
        ]) { _, new in new }
        if let waitSeconds {
            environment["FABRIC_STARVED_WAIT_SECONDS"] = String(waitSeconds)
        }
        self.environment = environment
    }
}

/// What the run's reports say about a starved call: each test's outcome by call, why the run failed, and the
/// Markdown report.
struct StarvedReport {
    /// Each test's outcome by call label and test ID without location.
    let outcomes: [String: String]
    /// Why the run failed.
    let failures: [String]
    /// build/test-report.md.
    let markdown: String

    /// The first line after the Markdown report's title.
    var firstLine: String {
        markdown.split(separator: "\n").dropFirst().first.map(String.init) ?? ""
    }

    /// The outcome of `test` in the call `label`.
    func outcome(_ label: String, _ test: String) -> String? {
        outcomes["\(label) \(test)"]
    }

    /// The report's layout, as far as these tests read it.
    private struct Layout: Decodable {
        /// One judged test.
        struct Test: Decodable {
            /// Its ID without location.
            let id: String
            /// The call that ran it.
            let suite: String
            /// Its outcome.
            let outcome: String
        }

        /// Every judged test.
        let tests: [Test]
        /// Why the run failed.
        let failures: [String]
    }

    /// The reports of the repository's only run.
    static func latest(in repository: RunnerStandIns) throws -> StarvedReport {
        let runs = try FileManager.default.contentsOfDirectory(at: repository.runRoot, includingPropertiesForKeys: nil)
        guard runs.count == 1, let run = runs.first else {
            throw ToolingError.runnerCallsUnexpected("expected one run folder, found \(runs.count)")
        }
        let layout = try JSONDecoder().decode(Layout.self, from: Data(contentsOf: run.appending(path: "test-report.json")))
        let markdown = try String(contentsOf: repository.repositoryRoot.appending(path: "build/test-report.md"), encoding: .utf8)
        return StarvedReport(
            outcomes: Dictionary(layout.tests.map { ("\($0.suite) \($0.id)", $0.outcome) }) { first, _ in first },
            failures: layout.failures, markdown: markdown)
    }
}
