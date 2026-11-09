import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh admit` and `gate` (docs/TESTING.md section 5, run-17 packages E-ADMIT-GATE and G-ADMIT-ONCE).
/// Admission selects, with `scripts/affected.py --admit`, the enclosing suites of the tests whose own files changed and
/// the self-tests of a changed test-support module, then runs two passes and repeats no test: a parallel pass that runs
/// every selected suite once at its normal width, judged on outcomes, and a serial pass that runs each new test once
/// more, alone, judged on its own duration against its class target. The runner tests use the stand-ins of
/// ``RunnerStandIns``: the recorded Beta bundle's `same()` (``AdmissionFixture/beta``) is the changed test, and each
/// pass's `swift test` writes a stream derived from it with the one run a test describes.
@Suite(.scratchDirectory)
struct RunnerAdmissionTests {
    /// A new test that fails its one run in the parallel pass is refused: the serial pass does not run, and the history
    /// holds that one failure, the only outcome the admission recorded.
    @Test func newTestThatFailsItsOneParallelRunIsRefusedBeforeTheSerialPass() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(parallel: .failing, serial: .fast)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()
        let outcomes = try await fixture.historyOutcomes(of: AdmissionFixture.beta)

        // Assert
        #expect(run.status == 1)
        #expect(run.standardError.contains("test.sh: admit: REFUSED"))
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == ["unit: the parallel pass failed, so the serial pass did not run its new tests"])
        #expect(report.failures.contains { $0.hasPrefix("FAILED \(AdmissionFixture.beta) (admit-parallel-unit)") })
        #expect(try fixture.swiftTestCalls().map(\.eventStreamLabel) == ["admit-parallel-unit"])
        #expect(outcomes == ["failed": 1])
    }

    /// A suite whose parallel pass fails before it makes a call (here `unit`, whose test target RecorderBetaTests has
    /// no bundle in the build folder, so no bundle starts) leaves no stream that names its new test, yet refuses the
    /// admission, though the change's other suite, integration, passes both its passes: the runner hands the report
    /// each failed pass. The serial pass skips unit.
    @Test func passThatFailsBeforeItsFirstCallRefusesTheAdmission() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(changing: [
            "Tests/RecorderBetaTests/BetaTests.swift": AdmissionFixture.betaFile(),
            "Tests/FabricIntegrationTests/BetaTests.swift": AdmissionFixture.betaFile(),
        ])
        let integration = try AdmissionFixture.betaBundle().running(once: .fast)
            .movingModule("RecorderBetaTests", to: "FabricIntegrationTests")
        let bin = try UnitBundles.folder(in: fixture.standIns, named: ["FabricCoreTests", "FabricIntegrationTests"])
        let environment = try fixture.streams(parallel: (integration, false), serial: (integration, false))
            .merging(["FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": "4"]) { _, new in new }

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1, "\(run.standardError)")
        #expect(run.standardError.contains("test.sh: unit test targets without a bundle in \(bin): RecorderBetaTests"))
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [
            "unit: the parallel pass failed before it made a call, so the serial pass did not run its new tests",
        ])
        #expect(try fixture.swiftTestCalls().map(\.eventStreamLabel) == ["admit-parallel-integration", "admit-serial-integration"])
    }

    /// The report refuses a planned suite whose pass made no call of it even when the runner names no failed pass (a
    /// suite `run_suite` does not know runs nothing and returns 0): without a stream nothing else shows that the suite's
    /// tests never ran.
    @Test func plannedSuiteThatAPassNeverCalledIsRefusedByTheReport() async throws {
        // Arrange
        let folder = try Tooling.makeScratchDirectory()
        let path = { (name: String) in folder.appending(path: name).path(percentEncoded: false) }
        try AdmissionFixture.betaBundle().running(once: .fast).movingModule("RecorderBetaTests", to: "FabricIntegrationTests")
            .write(to: folder.appending(path: "events.jsonl"))
        let files = [
            "plan.json": #"{"runs": [{"suite": "unit", "parallel": "^U", "serial": null}, "#
                + #"{"suite": "integration", "parallel": "^I", "serial": null}], "tests": [], "refused": []}"#,
            "manifest.tsv": "admit-parallel-integration\t0\t\(path("events.jsonl"))\t1\t\(path("xunit.xml"))\n",
        ]
        for (name, text) in files {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }

        // Act
        let result = try await Tooling.run(URL(filePath: "/usr/bin/python3"), arguments: [
            "-I", Tooling.script("test-report.py").path(percentEncoded: false), "--mode", "admit",
            "--manifest", path("manifest.tsv"), "--admission", path("plan.json"),
            "--verdicts", Tooling.script("test-verdicts.txt").path(percentEncoded: false),
            "--classes", Tooling.script("test-classes.txt").path(percentEncoded: false),
            "--budgets", Tooling.script("test-budgets.txt").path(percentEncoded: false),
            "--json", path("report.json"), "--markdown", path("report.md"), "--work-items", path("work-items.json"),
        ])
        let report = try JSONDecoder().decode(AdmissionReport.self, from: Data(contentsOf: folder.appending(path: "report.json")))

        // Assert
        #expect(result.status == 1, "\(result.standardError)")
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == ["unit: the parallel pass made no call of it"])
    }

    /// A change that edits one test and adds another to the same suite is admitted: the parallel pass runs both, the
    /// serial pass the new one alone, and the changed test, which the serial pass's stream never names, is not refused
    /// for it, since only a new test has a serial run.
    @Test func changedAndNewTestOfOneSuiteAreAdmittedWithOnlyTheNewOneRunSerially() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(
            changing: ["Tests/RecorderBetaTests/BetaTests.swift": AdmissionFixture.betaFile(extra: "    @Test func added() {}\n")],
            base: ["Tests/RecorderBetaTests/BetaTests.swift": AdmissionFixture.betaFile()])
        let run = try AdmissionFixture.betaBundle().running(once: .fast)
        let environment = try fixture.streams(
            parallel: (run.withFunction("same()", as: "added()", keeping: true), false),
            serial: (run.withFunction("same()", as: "added()", keeping: false), false))

        // Act
        let admission = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(admission.status == 0, "\(admission.standardError)")
        #expect(report.admission?.verdict == "admitted")
        #expect(report.admission?.tests.map { "\($0.name) \($0.new)" } == ["same false", "added true"])
        #expect(try fixture.swiftTestCalls().map(\.eventStreamLabel) == ["admit-parallel-unit", "admit-serial-unit"])
    }

    /// A new test whose one run in the serial pass is over the unit target is refused, though it passed and is under
    /// the ceiling; its 30 s in the parallel pass, over the ceiling, is never judged, since a parallel run's duration
    /// holds the other tests' time.
    @Test func newTestOverItsTargetInItsOneSerialRunIsRefused() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(parallel: .passing(seconds: 30), serial: .passing(seconds: 2))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [
            "\(AdmissionFixture.beta): new test took 2.000 s, over the unit target 1 s (serial pass of unit)",
        ])
        #expect(report.failures.filter { $0.hasPrefix("CEILING") }.isEmpty)
    }

    /// A changed test (one the merge base already declares) runs in the parallel pass alone: no serial call is made,
    /// and its 30 s there, over the unit ceiling, is never judged, so it is admitted.
    @Test func changedTestRunsOnlyInTheParallelPassWhereItsDurationIsNeverJudged() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .changedTest)
        let environment = try fixture.streams(parallel: .passing(seconds: 30), serial: .passing(seconds: 30))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(report.admission?.verdict == "admitted")
        #expect(report.admission?.tests.map(\.new) == [false])
        #expect(try fixture.swiftTestCalls().map(\.eventStreamLabel) == ["admit-parallel-unit"])
        #expect(report.failures.isEmpty)
    }

    /// The two passes, in order, each running a test once: the parallel pass at the default width without repetition
    /// arguments, narrowed to the changed test's suite; the serial pass with `--no-parallel` alone, narrowed to the new
    /// test itself, so a sibling test of its suite does not run twice. A width named by the caller's environment
    /// changes neither pass.
    @Test func parallelPassRunsTheChangedSuiteOnceAndTheSerialPassOnlyItsNewTest() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(parallel: .fast, serial: .fast)
            .merging(["SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": "3"]) { _, new in new }
        let same = TestID(module: "RecorderBetaTests", suites: ["SharedNameTests"], function: "same()", file: "BetaTests.swift")
        let sibling = TestID(module: "RecorderBetaTests", suites: ["SharedNameTests"], function: "kept()", file: "BetaTests.swift")
        let other = TestID(module: "RecorderBetaTests", suites: ["OtherTests"], function: "same()", file: "OtherTests.swift")

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let calls = try fixture.swiftTestCalls()
        let selections = try calls.map { try SwiftTestingSelection(words: $0.split(separator: " ").map(String.init)) }

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(calls.map(\.eventStreamLabel) == ["admit-parallel-unit", "admit-serial-unit"])
        #expect(calls.map(\.repetitionArguments) == [[], ["--no-parallel"]])
        #expect(selections.map { [same, sibling, other].filter($0.selects) } == [[same, sibling], [same]])
        #expect(try fixture.standIns.lines(of: fixture.standIns.widthLog) == ["unset", "unset"])
    }

    /// At the default unit bundle width (4), the parallel pass runs `unit` as `unit` always runs, one test process per
    /// bundle, and the changed test, found in its own bundle's stream, is admitted though the other bundle's stream
    /// never names it; the serial pass stays one `swift test` call with `--no-parallel`, so the new test's duration is
    /// its own. The build folder also holds an integration bundle, which `unit` never launches.
    @Test func parallelPassRunsUnitPerBundleAndFindsTheTestInItsOwnBundle() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.perBundle(fixture.streams(parallel: .fast, serial: .fast))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()
        let calls = try fixture.swiftTestCalls()

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(report.admission?.verdict == "admitted")
        #expect(try fixture.bundlesRun() == AdmissionUnitWidth.perBundle.expectedBundles)
        #expect(calls.map(\.eventStreamLabel) == ["admit-serial-unit"])
        #expect(calls.map(\.repetitionArguments) == [["--no-parallel"]])
    }

    /// A pass that did not run the changed test (its stream never names it: disabled, or outside the suite's
    /// selection) or ran it skipped refuses the admission with the refusal naming the pass, though nothing failed.
    @Test(arguments: AdmissionGap.unlisted)
    func changedTestThatAPassDidNotRunOrSkippedIsRefused(gap: AdmissionGap) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(parallel: gap.parallel, serial: gap.serial)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [gap.refusal])
        #expect(report.failures.contains("REFUSED \(gap.refusal)"))
    }

    /// A changed test skipped in every pass is admitted when scripts/allow/L21.txt names its function or enclosing
    /// type for its file (an opt-in test, a child-process entry, a generator the owner runs by hand), listed as not
    /// run with the entry's reason; entries naming another test of the file, the test in another file, or only a
    /// prefix of the test's function or suite leave the skip refused.
    @Test(arguments: AdmissionAllowance.allCases)
    func skippedTestIsAdmittedOnlyWhenTheAllowlistNamesIt(allowance: AdmissionAllowance) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(
            changing: AdmissionFixture.changed(.newTest), base: ["scripts/allow/L21.txt": allowance.allowlist])
        let environment = try fixture.streams(parallel: .skipped, serial: .skipped)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == allowance.expectedStatus, "\(run.standardError)")
        #expect(report.admission?.verdict == allowance.expectedVerdict)
        #expect(report.admission?.refusals == allowance.expectedRefusals)
        #expect(report.admission?.notRun == allowance.expectedNotRun)
        #expect(try fixture.swiftTestCalls().count == 2)
    }

    /// A changed test that scripts/allow/L21.txt names, skipped in the serial pass after passing the parallel pass,
    /// has an outcome that depends on the pass: refused as differing, never listed as not run. Per bundle, the
    /// parallel pass's call is `admit-parallel-unit-RecorderBetaTests` and the serial pass's `admit-serial-unit`, and
    /// the two still compare as `unit`.
    @Test(arguments: AdmissionUnitWidth.allCases)
    func allowListedTestSkippedInOnePassAndPassedInAnotherIsRefused(width: AdmissionUnitWidth) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(
            changing: AdmissionFixture.changed(.newTest), base: ["scripts/allow/L21.txt": AdmissionAllowance.function.allowlist])
        let environment = try width.applied(to: fixture.streams(parallel: .fast, serial: .skipped), in: fixture)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [
            "\(AdmissionFixture.beta): skipped in the serial pass and passed in the parallel pass of unit",
        ])
        #expect(report.admission?.notRun.isEmpty == true)
        #expect(try fixture.swiftTestCalls().map(\.eventStreamLabel) == width.expectedTestCalls)
        #expect(try fixture.bundlesRun() == width.expectedBundles)
    }

    /// A changed test that scripts/allow/L21.txt names and that runs is judged like any other: missing from the serial
    /// pass, or over its target there, it is refused as it would be without the entry.
    @Test(arguments: AdmissionGap.allowListed)
    func allowListedTestThatRunsIsJudgedLikeAnyOther(gap: AdmissionGap) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(
            changing: AdmissionFixture.changed(.newTest), base: ["scripts/allow/L21.txt": AdmissionAllowance.function.allowlist])
        let environment = try fixture.streams(parallel: gap.parallel, serial: gap.serial)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [gap.refusal])
        #expect(report.admission?.notRun.isEmpty == true)
    }

    /// A new test that passes the parallel pass and fails its serial run has an outcome that depends on the width or
    /// order: refused, naming both passes, and FLAKY, since the history now holds a pass and a failure of it on one
    /// tree. No run is repeated to find this; the two passes' single runs are what the history compares. Per bundle,
    /// the parallel pass's pass in `admit-parallel-unit-RecorderBetaTests` and the serial pass's failure in
    /// `admit-serial-unit` still compare as `unit`.
    @Test(arguments: AdmissionUnitWidth.allCases)
    func outcomeThatDiffersBetweenTheParallelAndSerialPassesIsRefusedAndFlaky(width: AdmissionUnitWidth) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try width.applied(to: fixture.streams(parallel: .fast, serial: .failing), in: fixture)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.refusals.contains(
            "\(AdmissionFixture.beta): passed in the parallel pass and failed in the serial pass of unit") == true)
        #expect(run.standardError.contains("FLAKY \(AdmissionFixture.beta) (unit: passed 1 and failed 1 times)"))
        #expect(try fixture.swiftTestCalls().map(\.eventStreamLabel) == width.expectedTestCalls)
        #expect(try fixture.bundlesRun() == width.expectedBundles)
    }

    /// A changed file declaring a Budget suite is refused before anything is built.
    @Test func budgetSuiteIsRefusedBeforeAnythingIsBuilt() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .budgetSuite)

        // Act
        let run = try await fixture.runner(["admit"], environment: fixture.standIns.environment)

        // Assert
        #expect(run.status == 1)
        #expect(run.standardError.contains("admit-refused RecorderBetaTests.ThroughputBudgetTests"))
        #expect(try fixture.standIns.lines(of: fixture.standIns.swiftLog).isEmpty)
    }

    /// A test whose function name holds `Budget` in an ordinary suite (a counted test that stays within a budget's
    /// rows) is admitted like any other: its suite runs it, since no suite selects or skips by the word, so only a
    /// suite named for a budget is refused.
    @Test func ordinarySuiteTestNamedForABudgetIsPlannedNotRefused() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(changing: [
            "Tests/RecorderBetaTests/CountTests.swift": "struct CountTests {\n    @Test func stepsStayWithinTheBudgetRows() {}\n}\n",
        ])

        // Act
        let run = try await fixture.runner(["admit"], environment: fixture.standIns.environment)

        // Assert
        #expect(!run.standardError.contains("admit-refused"))
        #expect(run.standardError.contains("test.sh: admit: admit-parallel unit "))
        #expect(run.standardError.contains("RecorderBetaTests\\.CountTests"))
    }

    /// A changed file declaring a report suite (`*ReportTests`, run only by `scripts/test.sh report`) is listed as not run
    /// with that reason and runs nothing, so its skips in every pass are never refused: the run passes without building.
    @Test func reportSuiteIsListedAsNotRunAndBuildsNothing() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .reportSuite)

        // Act
        let plan = try await fixture.plan()
        let run = try await fixture.runner(["admit"], environment: fixture.standIns.environment)

        // Assert
        #expect(plan.runs.isEmpty)
        #expect(plan.tests.isEmpty)
        #expect(plan.refused.isEmpty)
        #expect(plan.notRun.map(\.what) == ["RecorderBetaTests.SetupReportTests (Tests/RecorderBetaTests/SetupReportTests.swift)"])
        #expect(plan.notRun.allSatisfy { $0.reason.hasPrefix("report suite: runs only under scripts/test.sh report") })
        #expect(run.status == 0, "\(run.standardError)")
        #expect(try fixture.standIns.lines(of: fixture.standIns.swiftLog).isEmpty)
    }

    /// A change without test files or test-support modules has nothing to admit: the run passes without building.
    @Test func changeWithoutTestsAdmitsNothingAndBuildsNothing() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .helperOnly)

        // Act
        let run = try await fixture.runner(["admit"], environment: fixture.standIns.environment)

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(run.standardError.contains("nothing to admit"))
        #expect(try fixture.standIns.lines(of: fixture.standIns.swiftLog).isEmpty)
    }

    /// The gate lints with `--gate` against the base first (every rule but L6, which runs on the symbol graphs of the
    /// build right after it), then admits (the parallel and the serial pass), then runs every suite of `all`: one exit
    /// status, and no call repeats a test.
    @Test func gateLintsThenAdmitsThenRunsEverySuite() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(parallel: .fast, serial: .fast)
        var root = fixture.standIns.repositoryRoot.resolvingSymlinksInPath().path(percentEncoded: false)
        if root.hasSuffix("/") { root.removeLast() }

        // Act
        let run = try await fixture.runner(["gate"], environment: environment)
        let order = try fixture.standIns.lines(of: fixture.standIns.environmentLog).map { $0.split(separator: "\t").first.map(String.init) ?? "" }
        let calls = try fixture.swiftTestCalls()

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(try fixture.standIns.lines(of: fixture.standIns.lintLog).map { $0.split(separator: "\t").last.map(String.init) ?? "" }
            .map { $0.replacingOccurrences(of: root, with: "<root>") }
            == ["--gate --base develop --skip-rules L6", "--rules L6 --symbol-graphs <root>/.build/symbolgraphs"])
        #expect(order.first == "lint" && order.filter { $0 == "lint" }.count == 2)
        #expect(calls.count == 2 + 9)
        #expect(calls.prefix(2).map(\.eventStreamLabel) == ["admit-parallel-unit", "admit-serial-unit"])
        #expect(calls.allSatisfy { !$0.contains("--maximum-repetitions") && !$0.contains("--repeat-until") })
    }

    /// A failed step ends the gate before the next: a lint failure before anything is built, a refused admission
    /// before `all`.
    @Test(arguments: GateStop.allCases)
    func gateStopsAtTheFirstFailedStep(stop: GateStop) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(parallel: .fast, serial: stop.serial)

        // Act
        let run = try await fixture.runner(["gate"], environment: environment.merging(stop.environment) { _, new in new })

        // Assert
        #expect(run.status == 1)
        #expect(try fixture.swiftTestCalls().count == stop.expectedTestCalls)
    }

    /// A changed FabricTestTime file selects FabricTestTime's self-tests alone, in the parallel pass alone: neither its
    /// importers nor a serial pass. (The path is joined, not one literal: the test maps it and never reads it, which
    /// AffectedSelectionTests' oracle tells apart only that way.)
    @Test func changedFabricTestTimeFileSelectsOnlyItsSelfTests() async throws {
        // Arrange
        let paths = [["Sources", "FabricTestTime", "ManualClock.swift"].joined(separator: "/")]

        // Act
        let plan = try await AdmissionPlan.ofRepository(paths)

        // Assert
        #expect(plan.runs == [
            AdmissionPlan.Run(
                suite: "unit",
                parallel: #"^(?:FabricCoreTests\..*/(?:ManualTimeSourceTests)\.swift:|FabricCoreTests\..*/(?:TestWaitersTests)\.swift:"#
                    + #"|FabricCoreTests\..*/(?:ManualTimelineTests)\.swift:)"#,
                serial: nil),
        ])
        #expect(plan.tests.isEmpty && plan.refused.isEmpty)
    }

    /// Every test-support module of the repository (`FabricTest*`, `Fabric*Testing`) declares its self-tests (or that
    /// it has none), so a change to any of them is never refused for want of a declaration.
    @Test func everyTestSupportModuleDeclaresItsSelfTests() async throws {
        // Arrange
        let sources = Tooling.repositoryRoot.appending(path: "Sources", directoryHint: .isDirectory)
        let modules = try FileManager.default.contentsOfDirectory(atPath: sources.path(percentEncoded: false))
            .filter { $0.hasPrefix("FabricTest") || ($0.hasPrefix("Fabric") && $0.hasSuffix("Testing")) }.sorted()
        let paths = try modules.map { module in
            let folder = sources.appending(path: module, directoryHint: .isDirectory)
            let file = try FileManager.default.subpathsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
                .first { $0.hasSuffix(".swift") }
            return "Sources/\(module)/\(file ?? "")"
        }

        // Act
        let plan = try await AdmissionPlan.ofRepository(paths)

        // Assert
        #expect(modules.count >= 9)
        #expect(plan.refused.isEmpty)
        #expect(plan.runs.allSatisfy { $0.serial == nil })
    }

    /// A changed test file selects the enclosing suite of its tests and its file-scope test functions for the parallel
    /// pass, and only its new tests, each by its function and file, for the serial pass; it lists each test as new
    /// unless the merge base declares it. A test in a comment or string is no test, a helper file without tests selects
    /// nothing, an importer of a changed support module is not selected, and a support module without a declaration
    /// is refused.
    @Test func changedFilesSelectTheirEnclosingSuitesAndOnlyDeclaredSelfTests() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .mixed)

        // Act
        let plan = try await fixture.plan()

        // Assert
        #expect(plan.runs == [
            AdmissionPlan.Run(
                suite: "unit",
                parallel: #"^(?:FabricCoreTests\..*/(?:ClockSelfTests)\.swift:|RecorderBetaTests\.SharedNameTests(?:[/.]|$)|RecorderBetaTests\.loose\()"#,
                serial: #"^(?:RecorderBetaTests\.SharedNameTests/(?:[^/]+/)*added\([^/]*\)/BetaTests\.swift:"#
                    + #"|RecorderBetaTests\.loose\([^/]*\)/BetaTests\.swift:)"#),
        ])
        #expect(plan.tests.map { "\($0.name) \($0.new)" } == ["same false", "added true", "loose true"])
        #expect(plan.refused.map(\.what) == ["Sources/FabricTestOrphan/"])
        #expect(plan.notes.contains { $0.hasPrefix("Tests/RecorderBetaTests/Support.swift declares no tests") })
    }

    /// A changed file inside a folder Package.swift excludes from its test target (a lint fixture shaped like a test
    /// file) is never compiled: it admits nothing, whatever `@Test` it declares, and the plan notes it as not
    /// admitted, while the changed test file beside it is admitted as before.
    @Test func changedExcludedFixtureAdmitsNothingAndItsNeighbourStillIs() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .excludedFixture)

        // Act
        let plan = try await fixture.plan()

        // Assert
        #expect(plan.runs == [AdmissionRoute.run("unit", type: "SharedNameTests", test: "same", file: "BetaTests")])
        #expect(plan.tests.map { "\($0.name) \($0.new)" } == ["same true"])
        #expect(plan.refused.isEmpty && plan.notRun.isEmpty)
        #expect(plan.notes == [
            "\(AdmissionFixture.excludedFixture) is excluded from RecorderBetaTests by Package.swift: data for another test, "
                + "never compiled; not admitted",
        ])
    }

    /// A change holding an excluded fixture that declares tests is admitted when its real test passes both passes: no
    /// pass is asked to run the fixture's tests, so none is refused as not run.
    @Test func excludedFixtureDeclaringTestsLeavesTheAdmissionToTheRealTest() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .excludedFixture)
        let environment = try fixture.streams(parallel: .fast, serial: .fast)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(report.admission?.verdict == "admitted")
        #expect(report.admission?.refusals.isEmpty == true)
        #expect(report.admission?.tests.map(\.name) == ["same"])
    }

    /// Each changed suite goes to the suite of scripts/test.sh that runs it, or is refused or listed as not run: a
    /// CallsTests suite to `calls` alone, a WireBytes test of a unit target to `locale` alone and of a target suite to
    /// both, a Keychain or Gui test of a unit target is not run (it needs the owner), a LongTests suite is refused, and
    /// a changed `Fabric*Testing` module without a self-tests line is refused like a `FabricTest*` one. A routed new
    /// test is in its suite's serial pass too.
    @Test(arguments: AdmissionRoute.allCases)
    func changedSuiteIsRoutedToTheSuiteThatRunsItOrRefused(route: AdmissionRoute) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(changing: route.files)

        // Act
        let plan = try await fixture.plan()

        // Assert
        #expect(plan.runs == route.expectedRuns)
        #expect(plan.refused.map(\.what) == route.expectedRefused)
        #expect(plan.notRun.map(\.what) == route.expectedNotRun)
    }

    /// A declared edge of scripts/admit-edges.txt adds the generated suites a changed file runs through: a changed body
    /// file selects every suite generated from it and no other body's, a changed scenario file only the suites generated
    /// over its own cases (not those of a provider whose name starts with its own), and a new scenario file its new
    /// generated suites, in the serial pass too. Each case names the one edge that applied, so it fails when that
    /// edge's line is deleted from the repository's scripts/admit-edges.txt, which the fixture copies.
    @Test(arguments: AdmissionEdge.allCases)
    func declaredEdgeSelectsTheGeneratedSuitesOfAChangedFile(edge: AdmissionEdge) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(changing: edge.files, base: AdmissionEdge.baseFiles)

        // Act
        let plan = try await fixture.plan()

        // Assert
        #expect(plan.runs == edge.expectedRuns)
        #expect(plan.tests.map { "\($0.fileID) \($0.name) \($0.new)" } == edge.expectedTests)
        #expect(plan.edges.map { "\($0.from) -> \($0.selected.joined(separator: " "))" } == edge.expectedEdges)
        #expect(plan.refused.isEmpty && plan.notRun.isEmpty)
    }
}

/// The changed test's one run in a stand-in pass's stream: each pass runs a test once.
enum AdmissionRun {
    /// The test passes after `seconds` of its own.
    case passing(seconds: Double)
    /// The test records an expectation failure.
    case failing
    /// The test is skipped: a `testSkipped` event instead of its start and end.
    case skipped
    /// The stream never names the test (no `test` record of it), as a run that filtered it out writes it.
    case absent

    /// A pass in 10 ms.
    static let fast = AdmissionRun.passing(seconds: 0.01)

    /// Whether the run fails, so its `swift test` exits 1 as the real one does.
    var fails: Bool {
        if case .failing = self { true } else { false }
    }
}

/// A pass that leaves the changed test unjudged or judges it refused, with the refusal admission gives for it.
enum AdmissionGap: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The parallel pass's stream never names the test.
    case missingFromTheParallelPass
    /// The serial pass skips the test.
    case skippedInTheSerialPass
    /// The serial pass's stream never names the test.
    case missingFromTheSerialPass
    /// The serial pass's one run is over the unit target.
    case slowInTheSerialPass

    /// The gaps without an allowlist entry: a pass missing the test and a skip.
    static let unlisted: [AdmissionGap] = [.missingFromTheParallelPass, .skippedInTheSerialPass]
    /// The gaps of a test that scripts/allow/L21.txt names and that runs, refused as they are without the entry.
    static let allowListed: [AdmissionGap] = [.missingFromTheSerialPass, .slowInTheSerialPass]

    /// The case's name.
    var testDescription: String { rawValue }

    /// The parallel pass's run.
    var parallel: AdmissionRun {
        self == .missingFromTheParallelPass ? .absent : .fast
    }

    /// The serial pass's run.
    var serial: AdmissionRun {
        switch self {
        case .missingFromTheParallelPass: .fast
        case .skippedInTheSerialPass: .skipped
        case .missingFromTheSerialPass: .absent
        case .slowInTheSerialPass: .passing(seconds: 2)
        }
    }

    /// The admission's one refusal.
    var refusal: String {
        switch self {
        case .missingFromTheParallelPass:
            "RecorderBetaTests/BetaTests.swift same (new): did not run in the parallel pass of unit (disabled, or "
                + "outside the suite's selection)"
        case .skippedInTheSerialPass:
            "\(AdmissionFixture.beta): skipped in the serial pass of unit; a new or changed test must run"
        case .missingFromTheSerialPass:
            "RecorderBetaTests/BetaTests.swift same (new): did not run in the serial pass of unit (disabled, or "
                + "outside the suite's selection)"
        case .slowInTheSerialPass:
            "\(AdmissionFixture.beta): new test took 2.000 s, over the unit target 1 s (serial pass of unit)"
        }
    }
}

/// The width `unit` runs at in the parallel pass, which names its calls: one `swift test` call labelled
/// `admit-parallel-unit`, or one test process per bundle labelled `admit-parallel-unit-<Bundle>`, the runner's
/// default. The serial pass is one `admit-serial-unit` call at either width.
enum AdmissionUnitWidth: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The stand-ins' default: `FABRIC_UNIT_BUNDLE_WIDTH` 1.
    case oneCall
    /// `FABRIC_UNIT_BUNDLE_WIDTH` 4, with a build folder of the fixture's unit bundles and an integration bundle.
    case perBundle

    /// The case's name.
    var testDescription: String { rawValue }

    /// `environment` (the stand-ins' with each pass's stream) at this width.
    func applied(to environment: [String: String], in fixture: AdmissionFixture) throws -> [String: String] {
        switch self {
        case .oneCall: environment
        case .perBundle: try fixture.perBundle(environment)
        }
    }

    /// The `swift test` calls of the admission: the per-bundle parallel pass makes none.
    var expectedTestCalls: [String] {
        switch self {
        case .oneCall: ["admit-parallel-unit", "admit-serial-unit"]
        case .perBundle: ["admit-serial-unit"]
        }
    }

    /// The bundles the testing helper ran.
    var expectedBundles: Set<String> {
        switch self {
        case .oneCall: []
        case .perBundle: ["FabricCoreTests", "RecorderBetaTests"]
        }
    }
}

/// The scripts/allow/L21.txt of the admission fixture's base, with what admission makes of the changed test
/// `SharedNameTests.same()` skipped in every pass.
enum AdmissionAllowance: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// An entry names the test's function for its file.
    case function
    /// An entry names the test's enclosing suite for its file.
    case enclosingType
    /// Entries name another function of the file, and the test's function in another file.
    case otherSymbols
    /// Entries name a strict prefix of the test's function and of its enclosing suite, for its file.
    case namePrefixes

    /// The case's name.
    var testDescription: String { rawValue }

    /// The allowlist's text.
    var allowlist: String {
        let header = "# The admission fixture's allowlist.\n"
        return switch self {
        case .function: header + "Tests/RecorderBetaTests/BetaTests.swift:same  # generator the owner runs by hand\n"
        case .enclosingType: header + "Tests/RecorderBetaTests/BetaTests.swift:SharedNameTests  # opt-in suite\n"
        case .otherSymbols:
            header + "Tests/RecorderBetaTests/BetaTests.swift:other  # another test of the file\n"
                + "Tests/RecorderBetaTests/OtherTests.swift:same  # the same name in another file\n"
        case .namePrefixes:
            header + "Tests/RecorderBetaTests/BetaTests.swift:sam  # a prefix of the function\n"
                + "Tests/RecorderBetaTests/BetaTests.swift:SharedName  # a prefix of the suite\n"
        }
    }

    /// The runner's exit status.
    var expectedStatus: Int32 { admitted ? 0 : 1 }

    /// The admission's verdict.
    var expectedVerdict: String { admitted ? "admitted" : "refused" }

    /// Whether an entry names the test.
    private var admitted: Bool { self == .function || self == .enclosingType }

    /// The admission's refusals: the skip in each pass when no entry names the test.
    var expectedRefusals: [String] {
        switch self {
        case .function, .enclosingType: []
        case .otherSymbols, .namePrefixes:
            ["parallel", "serial"].map {
                "\(AdmissionFixture.beta): skipped in the \($0) pass of unit; a new or changed test must run"
            }
        }
    }

    /// What the admission lists as not run.
    var expectedNotRun: [AdmissionReport.Admission.Item] {
        switch self {
        case .function:
            [.init(what: AdmissionFixture.beta, reason: "skipped, as scripts/allow/L21.txt allows: generator the owner runs by hand")]
        case .enclosingType:
            [.init(what: AdmissionFixture.beta, reason: "skipped, as scripts/allow/L21.txt allows: opt-in suite")]
        case .otherSymbols, .namePrefixes: []
        }
    }
}

/// A changed file whose suite admission routes by a rule of its own, with the plan it gives.
enum AdmissionRoute: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A `CallsTests` suite of a unit target.
    case callsSuite
    /// A WireBytes suite of a unit target.
    case wireBytesInAUnitTarget
    /// A WireBytes suite of FabricIntegrationTests.
    case wireBytesInAnIntegrationTarget
    /// A suite named after the keychain in a unit target.
    case keychainSuite
    /// A test whose name holds Gui in a unit target.
    case guiTest
    /// A LongTests suite.
    case longSuite
    /// A changed `Fabric*Testing` module that scripts/support-self-tests.txt does not name.
    case undeclaredTestingModule

    /// The case's name.
    var testDescription: String { rawValue }

    /// The changed files.
    var files: [String: String] {
        switch self {
        case .callsSuite: ["Tests/RecorderBetaTests/VideoCallsTests.swift": Self.suite("VideoCallsTests", test: "connects")]
        case .wireBytesInAUnitTarget:
            ["Tests/RecorderBetaTests/EventWireBytesTests.swift": Self.suite("EventWireBytesTests", test: "encodes")]
        case .wireBytesInAnIntegrationTarget:
            ["Tests/FabricIntegrationTests/EventWireBytesTests.swift": Self.suite("EventWireBytesTests", test: "encodes")]
        case .keychainSuite: ["Tests/RecorderBetaTests/KeychainStoreTests.swift": Self.suite("KeychainStoreTests", test: "stores")]
        case .guiTest: ["Tests/RecorderBetaTests/WindowTests.swift": Self.suite("WindowTests", test: "opensTheGuiWindow")]
        case .longSuite: ["Tests/RecorderBetaTests/SyncLongTests.swift": Self.suite("SyncLongTests", test: "soaks")]
        case .undeclaredTestingModule: ["Sources/FabricOrphanTesting/Orphan.swift": "struct OrphanTesting { var changed = true }\n"]
        }
    }

    /// The plan's runs.
    var expectedRuns: [AdmissionPlan.Run] {
        switch self {
        case .callsSuite: [Self.run("calls", type: "VideoCallsTests", test: "connects", file: "VideoCallsTests")]
        case .wireBytesInAUnitTarget: [Self.run("locale", type: "EventWireBytesTests", test: "encodes", file: "EventWireBytesTests")]
        case .wireBytesInAnIntegrationTarget:
            [
                Self.run(
                    "integration", target: "FabricIntegrationTests", type: "EventWireBytesTests", test: "encodes",
                    file: "EventWireBytesTests"),
                Self.run(
                    "locale", target: "FabricIntegrationTests", type: "EventWireBytesTests", test: "encodes",
                    file: "EventWireBytesTests"),
            ]
        case .keychainSuite, .guiTest, .longSuite, .undeclaredTestingModule: []
        }
    }

    /// What the plan refuses.
    var expectedRefused: [String] {
        switch self {
        case .longSuite: ["RecorderBetaTests.SyncLongTests (Tests/RecorderBetaTests/SyncLongTests.swift)"]
        case .undeclaredTestingModule: ["Sources/FabricOrphanTesting/"]
        case .callsSuite, .wireBytesInAUnitTarget, .wireBytesInAnIntegrationTarget, .keychainSuite, .guiTest: []
        }
    }

    /// What the plan lists as not run.
    var expectedNotRun: [String] {
        switch self {
        case .keychainSuite: ["RecorderBetaTests.KeychainStoreTests (Tests/RecorderBetaTests/KeychainStoreTests.swift)"]
        case .guiTest: ["RecorderBetaTests.WindowTests (Tests/RecorderBetaTests/WindowTests.swift)"]
        case .callsSuite, .wireBytesInAUnitTarget, .wireBytesInAnIntegrationTarget, .longSuite, .undeclaredTestingModule: []
        }
    }

    /// A file declaring the suite `name` with the one test `test`.
    private static func suite(_ name: String, test: String) -> String {
        "struct \(name) {\n    @Test func \(test)() {}\n}\n"
    }

    /// The run of `suite` for the one new test `test()` of the suite `type` in `target`, declared in `<file>.swift`:
    /// the parallel pass runs the suite, the serial pass that test alone.
    static func run(
        _ suite: String, target: String = "RecorderBetaTests", type: String, test: String, file: String
    ) -> AdmissionPlan.Run {
        AdmissionPlan.Run(
            suite: suite, parallel: "^(?:\(target)\\.\(type)(?:[/.]|$))",
            serial: "^(?:\(target)\\.\(type)/(?:[^/]+/)*\(test)\\([^/]*\\)/\(file)\\.swift:)")
    }
}

/// A change of the agent-access generic tests' files, with the generated suites a declared edge of
/// scripts/admit-edges.txt selects for it. The base holds two body files, scenario files of `Alpha` and `AlphaWide`
/// (Tools/) and `FixtureBeta` (Framework/), and the suite generated from each body over each provider's cases.
enum AdmissionEdge: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `Generic/ArgumentsGeneric.swift` changes.
    case changedBody
    /// `Tools/AlphaToolTests.swift` changes.
    case changedScenarioFile
    /// `Framework/FixtureGammaToolTests.swift` appears with its two generated suites.
    case newScenarioFile

    /// The case's name.
    var testDescription: String { rawValue }

    /// The agent-access system tests' folder.
    static let folder = "Tests/FabricSystemTests/AgentAccess"

    /// The body files and their one function each.
    static let bodies = [("AnnotationsGeneric", "truthful"), ("ArgumentsGeneric", "malformed")]

    /// The base: the body files, the scenario files and every generated suite.
    static let baseFiles: [String: String] = {
        var files: [String: String] = [:]
        for (body, function) in bodies {
            files["\(folder)/Generic/\(body).swift"] = Self.body(body, function: function, statement: "")
            for provider in ["AlphaToolTests", "AlphaWideToolTests", "FixtureBetaToolTests"] {
                files[generated(body, provider)] = suite("\(provider)\(body)Tests", test: function)
            }
        }
        files["\(folder)/Tools/AlphaToolTests.swift"] = suite("AlphaToolTests", test: "alphaAnswers")
        files["\(folder)/Tools/AlphaWideToolTests.swift"] = suite("AlphaWideToolTests", test: "alphaWideAnswers")
        files["\(folder)/Framework/FixtureBetaToolTests.swift"] = suite("FixtureBetaToolTests", test: "betaAnswers")
        return files
    }()

    /// The changed files.
    var files: [String: String] {
        switch self {
        case .changedBody:
            ["\(Self.folder)/Generic/ArgumentsGeneric.swift": Self.body("ArgumentsGeneric", function: "malformed", statement: " _ = era ")]
        case .changedScenarioFile:
            ["\(Self.folder)/Tools/AlphaToolTests.swift": "struct AlphaToolTests {\n    @Test func alphaAnswers() { _ = 1 }\n}\n"]
        case .newScenarioFile:
            [
                "\(Self.folder)/Framework/FixtureGammaToolTests.swift": Self.suite("FixtureGammaToolTests", test: "gammaAnswers"),
                Self.generated("AnnotationsGeneric", "FixtureGammaToolTests"): Self.suite("FixtureGammaToolTestsAnnotationsGenericTests", test: "truthful"),
                Self.generated("ArgumentsGeneric", "FixtureGammaToolTests"): Self.suite("FixtureGammaToolTestsArgumentsGenericTests", test: "malformed"),
            ]
        }
    }

    /// The plan's one run, of `system`.
    var expectedRuns: [AdmissionPlan.Run] {
        switch self {
        case .changedBody:
            [Self.run(["AlphaToolTestsArgumentsGenericTests", "AlphaWideToolTestsArgumentsGenericTests", "FixtureBetaToolTestsArgumentsGenericTests"])]
        case .changedScenarioFile:
            [Self.run(["AlphaToolTests", "AlphaToolTestsAnnotationsGenericTests", "AlphaToolTestsArgumentsGenericTests"])]
        case .newScenarioFile:
            [
                Self.run(
                    ["FixtureGammaToolTests", "FixtureGammaToolTestsAnnotationsGenericTests", "FixtureGammaToolTestsArgumentsGenericTests"],
                    new: [("FixtureGammaToolTests", "gammaAnswers"), ("FixtureGammaToolTestsAnnotationsGenericTests", "truthful"),
                        ("FixtureGammaToolTestsArgumentsGenericTests", "malformed")]),
            ]
        }
    }

    /// The plan's tests: file, name and whether it is new.
    var expectedTests: [String] {
        switch self {
        case .changedBody:
            ["AlphaToolTests", "AlphaWideToolTests", "FixtureBetaToolTests"].map { "FabricSystemTests/\($0)ArgumentsGenericTests.swift malformed false" }
        case .changedScenarioFile:
            [
                "FabricSystemTests/AlphaToolTests.swift alphaAnswers false",
                "FabricSystemTests/AlphaToolTestsAnnotationsGenericTests.swift truthful false",
                "FabricSystemTests/AlphaToolTestsArgumentsGenericTests.swift malformed false",
            ]
        case .newScenarioFile:
            [
                "FabricSystemTests/FixtureGammaToolTests.swift gammaAnswers true",
                "FabricSystemTests/FixtureGammaToolTestsAnnotationsGenericTests.swift truthful true",
                "FabricSystemTests/FixtureGammaToolTestsArgumentsGenericTests.swift malformed true",
            ]
        }
    }

    /// The edges that applied: the changed file, then what its edge selected.
    var expectedEdges: [String] {
        switch self {
        case .changedBody:
            ["\(Self.folder)/Generic/ArgumentsGeneric.swift -> "
                + ["AlphaToolTests", "AlphaWideToolTests", "FixtureBetaToolTests"].map { Self.generated("ArgumentsGeneric", $0) }.joined(separator: " ")]
        case .changedScenarioFile:
            ["\(Self.folder)/Tools/AlphaToolTests.swift -> "
                + Self.bodies.map { Self.generated($0.0, "AlphaToolTests") }.joined(separator: " ")]
        case .newScenarioFile:
            ["\(Self.folder)/Framework/FixtureGammaToolTests.swift -> "
                + Self.bodies.map { Self.generated($0.0, "FixtureGammaToolTests") }.joined(separator: " ")]
        }
    }

    /// The suite generated from `body` over `provider`'s cases.
    static func generated(_ body: String, _ provider: String) -> String {
        "\(folder)/Generic/Generated/\(body)/\(provider)\(body)Tests.swift"
    }

    /// A body file declaring `function`, whose body holds `statement`.
    private static func body(_ name: String, function: String, statement: String) -> String {
        "enum \(name) {\n    static func \(function)(toolCase: ToolCase, era: MCPClientEra) async throws {\(statement)}\n}\n"
    }

    /// A file declaring the suite `name` with the one test `test`.
    private static func suite(_ name: String, test: String) -> String {
        "struct \(name) {\n    @Test func \(test)() {}\n}\n"
    }

    /// The `system` run of the suites `types` of FabricSystemTests, whose `new` tests (suite and function) the serial pass
    /// runs alone, each declared in the file named after its suite.
    private static func run(_ types: [String], new: [(String, String)] = []) -> AdmissionPlan.Run {
        AdmissionPlan.Run(
            suite: "system", parallel: "^(?:" + types.map { "FabricSystemTests\\.\($0)(?:[/.]|$)" }.joined(separator: "|") + ")",
            serial: new.isEmpty
                ? nil
                : "^(?:" + new.map { "FabricSystemTests\\.\($0.0)/(?:[^/]+/)*\($0.1)\\([^/]*\\)/\($0.0)\\.swift:" }.joined(separator: "|") + ")")
    }
}

/// The step a gate run fails at.
enum GateStop: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `lint.sh --gate` fails.
    case lint
    /// The admission is refused (the new test's serial run is over its target).
    case admission

    /// The case's name.
    var testDescription: String { rawValue }

    /// The stand-ins' environment for the failure.
    var environment: [String: String] {
        switch self {
        case .lint: ["FAKE_LINT_STATUS": "1"]
        case .admission: [:]
        }
    }

    /// The serial pass's run.
    var serial: AdmissionRun {
        switch self {
        case .lint: .fast
        case .admission: .passing(seconds: 2)
        }
    }

    /// `swift test` calls before the gate stops: none after a failed lint, the two passes after a refusal.
    var expectedTestCalls: Int {
        switch self {
        case .lint: 0
        case .admission: 2
        }
    }
}

/// What a change of the admission fixture holds, beside the committed base.
enum AdmissionChange {
    /// `Tests/RecorderBetaTests/BetaTests.swift` appears, declaring `SharedNameTests.same()`: a new test.
    case newTest
    /// The base declares `SharedNameTests.same()` and the change edits its body: a changed test.
    case changedTest
    /// A file declaring `ThroughputBudgetTests`.
    case budgetSuite
    /// A file declaring `SetupReportTests`, a report suite.
    case reportSuite
    /// A helper file of RecorderBetaTests without tests.
    case helperOnly
    /// The base declares `same()`; the change adds `added()` to its suite and a file-scope `loose()`, edits the helper,
    /// FabricTestTime and FabricTestOrphan.
    case mixed
    /// The new test of `newTest`, and a file declaring `ClockUserTests.sleeps()` in RecorderBetaTests' excluded
    /// Fixtures folder (``AdmissionFixture/excludedFixture``).
    case excludedFixture
}

/// A throwaway repository for admission: ``RunnerStandIns`` with scripts/affected.py, a graph of its own and its
/// self-tests file, committed on `develop`, and a change in the work tree. The graph holds three test-support modules,
/// FabricTestTime (whose self-tests are `ClockSelfTests`), FabricTestOrphan and FabricOrphanTesting (both undeclared),
/// and the test targets FabricCoreTests (`ClockSelfTests`, and `ImporterTests`, which uses the clock),
/// RecorderBetaTests (whose `Fixtures` folder the manifest excludes), FabricIntegrationTests (run by `integration`) and
/// FabricSystemTests (run by `system`). The repository's scripts/admit-edges.txt is copied in, so its edges apply.
struct AdmissionFixture {
    /// The stand-ins and their repository.
    let standIns: RunnerStandIns

    /// The changed test, the recorded Beta bundle's only function.
    static let beta = "RecorderBetaTests.SharedNameTests/same()"

    /// The fixture's Package.swift, which only its cached dump maps.
    static let manifest = "// The admission fixture's manifest; scripts/affected.py reads the cached dump of it.\n"

    /// The cached dump of `manifest`.
    static let dump = """
        {"targets": [
          {"name": "FabricTestTime", "type": "regular", "dependencies": [], "path": null},
          {"name": "FabricTestOrphan", "type": "regular", "dependencies": [], "path": null},
          {"name": "FabricOrphanTesting", "type": "regular", "dependencies": [], "path": null},
          {"name": "FabricCoreTests", "type": "test", "dependencies": [{"target": ["FabricTestTime", null]}], "path": null},
          {"name": "RecorderBetaTests", "type": "test", "dependencies": [{"target": ["FabricTestTime", null]}], "path": null,
           "exclude": ["Fixtures"]},
          {"name": "FabricIntegrationTests", "type": "test", "dependencies": [], "path": null},
          {"name": "FabricSystemTests", "type": "test", "dependencies": [], "path": null}
        ]}
        """

    /// The base: sources, the self-tests and an importer of FabricTestTime, the helper, and the self-tests file.
    static let baseFiles = [
        "Sources/FabricTestTime/Clock.swift": "struct Clock {}\n",
        "Sources/FabricTestOrphan/Orphan.swift": "struct Orphan {}\n",
        "Sources/FabricOrphanTesting/Orphan.swift": "struct OrphanTesting {}\n",
        "Tests/FabricCoreTests/ClockSelfTests.swift": "struct ClockSelfTests {\n    @Test func ticks() {}\n}\n",
        "Tests/FabricCoreTests/ImporterTests.swift": "struct ImporterTests {\n    @Test func usesTheClock() {}\n}\n",
        "Tests/RecorderBetaTests/Support.swift": "enum Support {}\n",
        "scripts/support-self-tests.txt": "FabricTestTime -> Tests/FabricCoreTests/ClockSelfTests.swift  # the fixture's self-tests\n",
    ]

    /// A lint fixture shaped like a test file of another target, in RecorderBetaTests' excluded Fixtures folder.
    static let excludedFixture = "Tests/RecorderBetaTests/Fixtures/lint/L17/bad-case/Tests/FabricCoreTests/ClockUserTests.swift"

    /// The Beta test file declaring `same()`, with `extra` inside the suite and `after` it.
    static func betaFile(extra: String = "", after: String = "") -> String {
        "@Suite struct SharedNameTests {\n    @Test func same() {\n        #expect(2 * 2 == 4)\n    }\n\(extra)}\n\(after)"
    }

    /// The fixture with `change` in its work tree, and RecorderBetaTests classified as unit tests.
    static func make(change: AdmissionChange) async throws -> AdmissionFixture {
        let declared = change == .changedTest || change == .mixed
        return try await make(changing: changed(change), base: declared ? ["Tests/RecorderBetaTests/BetaTests.swift": betaFile()] : [:])
    }

    /// The fixture whose base also holds `base` and whose work tree changes `files` over it.
    static func make(changing files: [String: String], base extra: [String: String] = [:]) async throws -> AdmissionFixture {
        let standIns = try await RunnerStandIns.make()
        let root = standIns.repositoryRoot
        let base = baseFiles.merging(["Package.swift": manifest]) { first, _ in first }.merging(extra) { _, new in new }
        try write(base, under: root)
        try FileManager.default.copyItem(at: Tooling.script("affected.py"), to: root.appending(path: "scripts/affected.py"))
        try FileManager.default.copyItem(at: Tooling.script("admit-edges.txt"), to: root.appending(path: "scripts/admit-edges.txt"))
        try standIns.classify("RecorderBetaTests", as: "unit")
        try await standIns.git(["add", "-A"])
        try await standIns.git(["commit", "-q", "-m", "Admission fixture"])
        try write(files, under: root)
        let digest = try await Tooling.run(URL(filePath: "/usr/bin/shasum"), arguments: ["-a", "256", root.appending(path: "Package.swift").path(percentEncoded: false)])
        let name = digest.standardOutput.split(separator: " ").first.map(String.init) ?? ""
        try write([".build/affected/dump-\(name).json": dump], under: root)
        return AdmissionFixture(standIns: standIns)
    }

    /// The files `change` writes over the base.
    static func changed(_ change: AdmissionChange) -> [String: String] {
        switch change {
        case .newTest:
            ["Tests/RecorderBetaTests/BetaTests.swift": betaFile()]
        case .changedTest:
            ["Tests/RecorderBetaTests/BetaTests.swift": betaFile().replacingOccurrences(of: "2 * 2 == 4", with: "3 * 3 == 9")]
        case .budgetSuite:
            ["Tests/RecorderBetaTests/ThroughputBudgetTests.swift": "struct ThroughputBudgetTests {\n    @Test func fast() {}\n}\n"]
        case .reportSuite:
            ["Tests/RecorderBetaTests/SetupReportTests.swift": "struct SetupReportTests {\n    @Test func setupReport() {}\n}\n"]
        case .helperOnly:
            ["Tests/RecorderBetaTests/Support.swift": "enum Support { static let changed = 1 }\n"]
        case .mixed:
            [
                "Tests/RecorderBetaTests/BetaTests.swift": betaFile(
                    extra: "    // @Test func commented() {}\n    @Test func added() {\n        _ = \"struct Fake { @Test func quoted() {} }\"\n    }\n",
                    after: "@Test func loose() {}\n"),
                "Tests/RecorderBetaTests/Support.swift": "enum Support { static let changed = 1 }\n",
                "Sources/FabricTestTime/Clock.swift": "struct Clock { var ticks = 0 }\n",
                "Sources/FabricTestOrphan/Orphan.swift": "struct Orphan { var changed = true }\n",
            ]
        case .excludedFixture:
            [
                "Tests/RecorderBetaTests/BetaTests.swift": betaFile(),
                excludedFixture: "struct ClockUserTests {\n    @Test func sleeps() {}\n}\n",
            ]
        }
    }

    /// Writes `files` (repository path to text) under `root`, making their folders.
    static func write(_ files: [String: String], under root: URL) throws {
        for (path, text) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// The stand-ins' environment with each pass's stream: the Beta bundle run once as each pass describes, each
    /// pass's `swift test` exiting 1 when its run fails and 0 otherwise, as the real one does.
    func streams(parallel: AdmissionRun, serial: AdmissionRun) throws -> [String: String] {
        let bundle = try Self.betaBundle()
        return try streams(
            parallel: (bundle.running(once: parallel), parallel.fails), serial: (bundle.running(once: serial), serial.fails))
    }

    /// The stand-ins' environment with each pass's `swift test` writing the given stream and exiting 1 when `fails`.
    func streams(parallel: (stream: EventStream, fails: Bool), serial: (stream: EventStream, fails: Bool)) throws -> [String: String] {
        var environment = standIns.environment
        let passes = [
            ("FAKE_SWIFT_EVENTS", "FAKE_SWIFT_TEST_STATUS", parallel),
            ("FAKE_SWIFT_SERIAL_EVENTS", "FAKE_SWIFT_SERIAL_STATUS", serial),
        ]
        for (events, status, pass) in passes {
            let file = standIns.scratch.appending(path: "\(events).jsonl")
            try pass.stream.write(to: file)
            environment[events] = file.path(percentEncoded: false)
            environment[status] = pass.fails ? "1" : "0"
        }
        return environment
    }

    /// `environment` with the parallel pass running `unit` per bundle (``AdmissionUnitWidth/perBundle``): a build
    /// folder of FabricCoreTests, RecorderBetaTests and FabricIntegrationTests, and the parallel pass's stream written
    /// by RecorderBetaTests' test process, so FabricCoreTests' process and a parallel `swift test` call write none.
    func perBundle(_ environment: [String: String]) throws -> [String: String] {
        let bin = try UnitBundles.folder(in: standIns, named: ["FabricCoreTests", "RecorderBetaTests", "FabricIntegrationTests"])
        var environment = environment.merging(["FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": "4"]) { _, new in new }
        environment["FAKE_HELPER_EVENTS_RecorderBetaTests"] = environment["FAKE_SWIFT_EVENTS"]
        environment["FAKE_SWIFT_EVENTS"] = "none"
        return environment
    }

    /// The bundles the stand-in testing helper ran, none when no pass ran `unit` per bundle.
    func bundlesRun() throws -> Set<String> {
        try Set(standIns.lines(of: standIns.helperLog).map { $0.split(separator: "\t").first.map(String.init) ?? "" })
    }

    /// The recorded Beta bundle's stream: the suite `SharedNameTests` and its one test `same()` (``beta``).
    static func betaBundle() throws -> EventStream {
        try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
    }

    /// Runs the runner with `arguments`.
    func runner(_ arguments: [String], environment: [String: String]) async throws -> ProcessResult {
        try await Tooling.run(standIns.runner, arguments: arguments, environment: environment)
    }

    /// The `swift test` calls the stand-in compiler driver recorded, in order.
    func swiftTestCalls() throws -> [String] {
        try standIns.lines(of: standIns.swiftLog).filter { $0.hasPrefix("test ") }
    }

    /// The JSON report of the admission (the newest run folder's `admission-report.json`).
    func admissionReport() throws -> AdmissionReport {
        let runs = try FileManager.default.contentsOfDirectory(atPath: standIns.runRoot.path(percentEncoded: false)).sorted()
        guard let latest = runs.last else {
            throw ToolingError.runnerCallsUnexpected("the runner made no run folder")
        }
        let url = standIns.runRoot.appending(path: "\(latest)/admission-report.json")
        return try JSONDecoder().decode(AdmissionReport.self, from: Data(contentsOf: url))
    }

    /// How many passed and failed outcomes the history holds for `testID`, by outcome.
    func historyOutcomes(of testID: String) async throws -> [String: Int] {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: [
                "-I", "-c",
                "import json, sqlite3, sys; c = sqlite3.connect(sys.argv[1]); print(json.dumps(dict(c.execute("
                    + "'SELECT outcome, count(*) FROM outcomes WHERE test_id = ? GROUP BY outcome', (sys.argv[2],)).fetchall())))",
                standIns.history.path(percentEncoded: false), testID,
            ])
        guard result.status == 0 else {
            throw ToolingError.runnerCallsUnexpected("cannot read the history: \(result.standardError)")
        }
        return try JSONDecoder().decode([String: Int].self, from: Data(result.standardOutput.utf8))
    }

    /// The admission plan of the work tree's change against develop.
    func plan() async throws -> AdmissionPlan {
        try await AdmissionPlan.run(repository: standIns.repositoryRoot, arguments: [])
    }
}

/// The parts of scripts/affected.py's admission plan the tests read.
struct AdmissionPlan: Decodable {
    /// One suite's passes.
    struct Run: Decodable, Equatable, CustomStringConvertible {
        /// The scripts/test.sh suite.
        let suite: String
        /// The parallel pass's pattern: every selected suite and self-test.
        let parallel: String
        /// The serial pass's pattern, the new tests alone; nil when the suite holds no new test.
        let serial: String?

        /// The run, for failure messages.
        var description: String { "\(suite): \(parallel) / \(serial ?? "-")" }
    }

    /// One test of a changed file.
    struct Test: Decodable {
        /// Its file, `Target/File.swift`.
        let fileID: String
        /// The function's name.
        let name: String
        /// Whether the merge base does not declare it.
        let new: Bool
    }

    /// A declared edge of scripts/admit-edges.txt that applied.
    struct Edge: Decodable {
        /// The changed file it applied to.
        let from: String
        /// The test files it selected.
        let selected: [String]
    }

    /// Something refused or not run, with why.
    struct Item: Decodable {
        /// The suite, file or folder.
        let what: String
        /// Why.
        let reason: String
    }

    /// The suites and their passes.
    let runs: [Run]
    /// The tests of the changed files.
    let tests: [Test]
    /// What cannot be admitted.
    let refused: [Item]
    /// What only opt-in runs run.
    let notRun: [Item]
    /// Notes on changed files that select nothing.
    let notes: [String]
    /// The declared edges that applied.
    let edges: [Edge]

    /// The plan of `paths` in this repository, mapped through the package graph SwiftPM evaluated.
    static func ofRepository(_ paths: [String]) async throws -> AdmissionPlan {
        let graph = try Tooling.makeScratchDirectory().appending(path: "graph.json")
        try await EvaluatedManifest.checkedIn().dump.write(to: graph)
        return try await run(repository: Tooling.repositoryRoot, arguments: ["--graph", graph.path(percentEncoded: false), "--paths"] + paths)
    }

    /// Runs `scripts/affected.py --admit` under the system Python, as scripts/test.sh runs it.
    static func run(repository: URL, arguments: [String]) async throws -> AdmissionPlan {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", Tooling.script("affected.py").path(percentEncoded: false), "--repo", repository.path(percentEncoded: false),
                "--admit"] + arguments)
        guard result.status == 0 else {
            throw ToolingError.runnerCallsUnexpected("affected.py --admit exited \(result.status): \(result.standardError)")
        }
        return try JSONDecoder().decode(AdmissionPlan.self, from: Data(result.standardOutput.utf8))
    }
}

/// The parts of `admission-report.json` the tests read.
struct AdmissionReport: Decodable {
    /// The admission's outcome.
    struct Admission: Decodable {
        /// One test of a changed file.
        struct Test: Decodable {
            /// The function's name.
            let name: String
            /// Whether it is new.
            let new: Bool
        }

        /// Something not run, with why.
        struct Item: Decodable, Equatable {
            /// The suite, file or test.
            let what: String
            /// Why.
            let reason: String
        }

        /// admitted or refused.
        let verdict: String
        /// The admission's own refusals.
        let refusals: [String]
        /// The tests of the changed files.
        let tests: [Test]
        /// What the admission did not run: the plan's opt-in tests and the allow-listed tests skipped in every pass.
        let notRun: [Item]
    }

    /// Every reason the run failed (refusals among them).
    let failures: [String]
    /// The admission's outcome.
    let admission: Admission?
}

extension String {
    /// The repetition and serial arguments of a recorded `swift test` call, in order: admission passes none of the
    /// repetition ones, so any found is a pass that repeats a test.
    fileprivate var repetitionArguments: [String] {
        let words = split(separator: " ").map(String.init)
        var found: [String] = []
        var index = 0
        while index < words.count {
            switch words[index] {
            case "--repeat-until", "--maximum-repetitions":
                found += words[index..<min(index + 2, words.count)]
                index += 2
            case "--no-parallel":
                found.append(words[index])
                index += 1
            default:
                index += 1
            }
        }
        return found
    }

    /// The label of a recorded `swift test` call: the `<label>` of the `events-<label>.jsonl` its
    /// `--event-stream-output-path` names, empty when it names none.
    fileprivate var eventStreamLabel: String {
        let words = split(separator: " ").map(String.init)
        guard let option = words.firstIndex(of: "--event-stream-output-path"), option + 1 < words.count else { return "" }
        let name = words[option + 1].split(separator: "/").last.map(String.init) ?? ""
        guard name.hasPrefix("events-"), name.hasSuffix(".jsonl") else { return "" }
        return String(name.dropFirst("events-".count).dropLast(".jsonl".count))
    }
}

extension EventStream {
    /// The stream of a one-bundle run (the recorded Beta bundle) that runs its suite and test once, as one pass of
    /// admission writes it: the test lasting the run's seconds, a failing run recording an expectation failure and a
    /// skipped one a `testSkipped` event in place of the test's start and end. An absent run never names the test (no
    /// `test` record of a function), as a run that filtered it out writes it.
    func running(once run: AdmissionRun) throws -> EventStream {
        let records = try lines.map(Self.decode)
        guard let started = records.firstIndex(where: { $0.payloadKind == "runStarted" }),
            let ended = records.lastIndex(where: { $0.payloadKind == "runEnded" }), started < ended,
            let origin = records[started].instant
        else {
            throw ToolingError.scratchSetupFailed("the stream holds no run to rewrite")
        }
        if case .absent = run {
            let header = zip(lines[...started], records[...started]).filter { $0.1.payloadKind != "function" }.map(\.0)
            return EventStream(lines: header + [lines[ended]] + lines[(ended + 1)...])
        }
        var result = Array(lines[...started])
        var clock = origin
        for record in records[(started + 1)..<ended] {
            var payload = record.json["payload"] as? [String: Any] ?? [:]
            let isFunction = payload["iteration"] != nil
            if isFunction, case .skipped = run {
                guard record.payloadKind == "testStarted" else {
                    continue
                }
                payload["kind"] = "testSkipped"
                payload["messages"] = [["symbol": "skip", "text": "Test same() skipped."]]
            }
            if record.payloadKind == "testEnded" && isFunction, case .passing(let seconds) = run {
                clock += seconds
            } else {
                clock += 0.001
            }
            payload["instant"] = ["absolute": clock, "since1970": clock]
            var copy = record
            copy.json["payload"] = payload
            result.append(try copy.serialized())
            if record.payloadKind == "testStarted" && isFunction, case .failing = run {
                let issue: [String: Any] = [
                    "kind": "issueRecorded", "testID": payload["testID"] ?? "", "iteration": payload["iteration"] ?? 1,
                    "instant": ["absolute": clock, "since1970": clock], "messages": [],
                    "issue": ["isKnown": false, "isFailure": true, "severity": "error"],
                ]
                result.append(try EventRecord(json: ["kind": "event", "version": "6.4.0", "payload": issue]).serialized())
            }
        }
        var last = records[ended]
        var payload = last.json["payload"] as? [String: Any] ?? [:]
        payload["instant"] = ["absolute": clock + 0.001, "since1970": clock + 0.001]
        last.json["payload"] = payload
        result.append(try last.serialized())
        return EventStream(lines: result + lines[(ended + 1)...])
    }

    /// The stream with each line naming the function `old` (its `test` record and its events) followed by a copy naming
    /// `new` instead, as a run of the two tests side by side writes it; with `keeping` false the copy replaces the line,
    /// as a run of `new` alone writes it.
    func withFunction(_ old: String, as new: String, keeping: Bool) -> EventStream {
        EventStream(lines: lines.flatMap { line in
            guard line.contains(old) else { return [line] }
            let copy = line.replacingOccurrences(of: old, with: new)
            return keeping ? [line, copy] : [copy]
        })
    }

    /// The stream with the module `old` named `new` throughout: its test IDs and file IDs.
    func movingModule(_ old: String, to new: String) -> EventStream {
        EventStream(lines: lines.map { $0.replacingOccurrences(of: old, with: new) })
    }

    /// One line parsed.
    private static func decode(_ line: String) throws -> EventRecord {
        guard let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw ToolingError.scratchSetupFailed("a fixture line is not a JSON object: \(line)")
        }
        return EventRecord(json: json)
    }
}

extension EventRecord {
    /// The event's absolute instant, if it carries one.
    fileprivate var instant: Double? {
        ((json["payload"] as? [String: Any])?["instant"] as? [String: Any])?["absolute"] as? Double
    }
}
