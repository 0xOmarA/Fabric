import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh admit` and `gate` (docs/TESTING.md section 5, run-17 package E-ADMIT-GATE). Admission selects, with
/// `scripts/affected.py --admit`, the enclosing suites of the tests whose own files changed and the self-tests of a
/// changed test-support module, then runs a repetition pass, a contention pass at 4x the CPU count judged on outcomes
/// only, and a serial pass whose own durations judge a new test's median and every test's ceiling. The runner tests use
/// the stand-ins of ``RunnerStandIns``: the recorded Beta bundle's `same()` (``AdmissionFixture/beta``) is the changed
/// test, and each pass's `swift test` writes a stream derived from it with the iterations a test describes.
@Suite(.scratchDirectory)
struct RunnerAdmissionTests {
    /// A new test that passes six iterations and fails the seventh is refused: the repetition pass fails, the later
    /// passes do not run, and all seven iterations are in the history.
    @Test func standInThatFailsOnItsSeventhIterationIsRefused() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let failing = Array(repeating: AdmissionIteration.passing(seconds: 0.01), count: 6) + [.failing]
        let environment = try fixture.streams(repeat: failing)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()
        let outcomes = try await fixture.historyOutcomes(of: AdmissionFixture.beta)

        // Assert
        #expect(run.status == 1)
        #expect(run.standardError.contains("test.sh: admit: REFUSED"))
        #expect(report.admission?.verdict == "refused")
        #expect(report.failures.contains { $0.hasPrefix("FAILED \(AdmissionFixture.beta) (admit-repeat-unit)") })
        #expect(try fixture.swiftTestCalls().count == 1)
        #expect(outcomes == ["passed": 6, "failed": 1])
    }

    /// A new test over the unit ceiling in every iteration of the contention pass, and fast when it runs alone, is
    /// admitted: the contention pass, run at four times the CPU count, judges outcomes only. A width named by the
    /// caller's environment (an outer contention pass's) changes no pass: the others run at the default width.
    @Test func standInSlowOnlyUnderContentionIsAdmitted() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: Array(repeating: .passing(seconds: 30), count: 5),
            serial: AdmissionIteration.fast(3)
        ).merging(["SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": "3"]) { _, new in new }

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(run.standardError.contains("test.sh: admit: ADMITTED"))
        #expect(report.admission?.verdict == "admitted")
        #expect(try fixture.standIns.lines(of: fixture.standIns.widthLog) == ["unset", "\(4 * ProcessInfo.processInfo.processorCount)", "unset"])
    }

    /// A new test whose median own duration in the serial pass is over the unit target is refused, though every
    /// iteration passed and none is over the ceiling.
    @Test func standInSlowInTheSerialPassIsRefused() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5),
            serial: [.passing(seconds: 2), .passing(seconds: 0.1), .passing(seconds: 2)])

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [
            "\(AdmissionFixture.beta): new test median 2.000 s over the unit target 1 s (serial pass of unit)",
        ])
    }

    /// The serial pass judges a changed test (one the merge base already declares) on its ceiling alone: a median over
    /// the target is admitted, one iteration over the ceiling is refused.
    @Test(arguments: SerialTiming.allCases)
    func changedTestIsJudgedOnItsCeilingAlone(timing: SerialTiming) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .changedTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5), serial: timing.iterations)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == timing.expectedStatus, "\(run.standardError)")
        #expect(report.admission?.tests.map(\.new) == [false])
        #expect(report.failures.filter { $0.hasPrefix("CEILING") }.count == timing.ceilingBreaches)
    }

    /// The order every pass runs in, and its arguments: the repetition pass 20 iterations until a failure, the
    /// contention pass 5, the serial pass 3 with `--no-parallel`, each narrowed to the changed test's suite.
    @Test func passesRunInOrderWithTheirRepetitionsNarrowedToTheChangedSuite() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5), serial: AdmissionIteration.fast(3))
        let same = TestID(module: "RecorderBetaTests", suites: ["SharedNameTests"], function: "same()", file: "BetaTests.swift")
        let other = TestID(module: "RecorderBetaTests", suites: ["OtherTests"], function: "same()", file: "OtherTests.swift")

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let calls = try fixture.swiftTestCalls()
        let selections = try calls.map { try SwiftTestingSelection(words: $0.split(separator: " ").map(String.init)) }

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(calls.map { $0.repetitionArguments } == [
            ["--repeat-until", "fail", "--maximum-repetitions", "20"],
            ["--repeat-until", "fail", "--maximum-repetitions", "5"],
            ["--no-parallel", "--maximum-repetitions", "3"],
        ])
        #expect(selections.map { [same, other].filter($0.selects) } == [[same], [same], [same]])
    }

    /// At the default unit bundle width (4), every admission pass still runs `unit` as one `swift test` call that carries
    /// the pass's repetitions, and the serial pass's `--no-parallel`: a bundle's helper call gets neither, so a pass
    /// split into bundles would run the changed test once, in parallel, and admit it. The build folder holds the
    /// bundles of both unit targets, so a runner that split a pass would launch them.
    @Test func everyUnitPassStaysOneSwiftTestCallWithItsRepetitionsAtTheBundleWidth() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let bin = try UnitBundles.folder(
            in: fixture.standIns, named: ["FabricCoreTests", "RecorderBetaTests", "FabricIntegrationTests"])
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5), serial: AdmissionIteration.fast(3)
        ).merging(["FAKE_SWIFT_BIN_PATH": bin, "FABRIC_UNIT_BUNDLE_WIDTH": "4"]) { _, new in new }

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let calls = try fixture.swiftTestCalls()

        // Assert
        #expect(run.status == 0, "\(run.standardError)")
        #expect(try fixture.standIns.lines(of: fixture.standIns.helperLog).isEmpty)
        #expect(calls.map(\.eventStreamLabel) == ["admit-repeat-unit", "admit-contention-unit", "admit-serial-unit"])
        #expect(calls.map(\.repetitionArguments) == [
            ["--repeat-until", "fail", "--maximum-repetitions", "20"],
            ["--repeat-until", "fail", "--maximum-repetitions", "5"],
            ["--no-parallel", "--maximum-repetitions", "3"],
        ])
    }

    /// A pass that ran the changed test fewer times than it asks, with nothing failing (a test that stopped repeating),
    /// refuses the admission.
    @Test func admissionRefusesATestThatRanTooFewIterations() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(12), contention: AdmissionIteration.fast(5), serial: AdmissionIteration.fast(3))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.refusals == ["\(AdmissionFixture.beta): ran 12 of 20 iterations in the repeat pass of unit"])
    }

    /// A pass that did not run the changed test (its stream never names it: disabled, or outside the suite's
    /// selection) or ran it skipped refuses the admission with the refusal naming the pass, though nothing failed.
    @Test(arguments: AdmissionGap.unlisted)
    func changedTestThatAPassDidNotRunOrSkippedIsRefused(gap: AdmissionGap) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: gap.contention, serial: gap.serial)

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
        let environment = try fixture.streams(
            repeat: Array(repeating: .skipped, count: 20), contention: Array(repeating: .skipped, count: 5),
            serial: Array(repeating: .skipped, count: 3))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == allowance.expectedStatus, "\(run.standardError)")
        #expect(report.admission?.verdict == allowance.expectedVerdict)
        #expect(report.admission?.refusals == allowance.expectedRefusals)
        #expect(report.admission?.notRun == allowance.expectedNotRun)
        #expect(try fixture.swiftTestCalls().count == 3)
    }

    /// A changed test that scripts/allow/L21.txt names, skipped in the serial pass after passing the repetition and
    /// contention passes, has an outcome that depends on the pass: refused as differing, never listed as not run.
    @Test func allowListedTestSkippedInOnePassAndPassedInAnotherIsRefused() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(
            changing: AdmissionFixture.changed(.newTest), base: ["scripts/allow/L21.txt": AdmissionAllowance.function.allowlist])
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5),
            serial: Array(repeating: .skipped, count: 3))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [
            "\(AdmissionFixture.beta): skipped in the serial pass and passed in the contention, repeat pass of unit",
        ])
        #expect(report.admission?.notRun.isEmpty == true)
    }

    /// A changed test that scripts/allow/L21.txt names and that runs is judged like any other: missing from a pass,
    /// stopped repeating early, or slow in the serial pass, it is refused as it would be without the entry.
    @Test(arguments: AdmissionGap.allowListed)
    func allowListedTestThatRunsIsJudgedLikeAnyOther(gap: AdmissionGap) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(
            changing: AdmissionFixture.changed(.newTest), base: ["scripts/allow/L21.txt": AdmissionAllowance.function.allowlist])
        let environment = try fixture.streams(repeat: gap.repeat, contention: gap.contention, serial: gap.serial)

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.verdict == "refused")
        #expect(report.admission?.refusals == [gap.refusal])
        #expect(report.admission?.notRun.isEmpty == true)
    }

    /// A test that passes the repetition pass and fails under contention has an outcome that depends on the width:
    /// refused, naming both passes, and the serial pass does not run.
    @Test func outcomeThatDiffersUnderContentionIsRefused() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(4) + [.failing],
            serial: AdmissionIteration.fast(3))

        // Act
        let run = try await fixture.runner(["admit"], environment: environment)
        let report = try fixture.admissionReport()

        // Assert
        #expect(run.status == 1)
        #expect(report.admission?.refusals.contains(
            "\(AdmissionFixture.beta): passed in the repeat pass and failed in the contention pass of unit") == true)
        #expect(try fixture.swiftTestCalls().count == 2)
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
        #expect(run.standardError.contains("test.sh: admit: admit-run unit "))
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
    /// build right after it), then admits, then runs every suite of `all`: one exit status.
    @Test func gateLintsThenAdmitsThenRunsEverySuite() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5), serial: AdmissionIteration.fast(3))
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
        #expect(calls.count == 3 + 9)
        #expect(calls.prefix(3).allSatisfy { $0.contains("--maximum-repetitions") })
        #expect(calls.dropFirst(3).allSatisfy { !$0.contains("--maximum-repetitions") })
    }

    /// A failed step ends the gate before the next: a lint failure before anything is built, a refused admission
    /// before `all`.
    @Test(arguments: GateStop.allCases)
    func gateStopsAtTheFirstFailedStep(stop: GateStop) async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .newTest)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5), serial: stop.serial)

        // Act
        let run = try await fixture.runner(["gate"], environment: environment.merging(stop.environment) { _, new in new })

        // Assert
        #expect(run.status == 1)
        #expect(try fixture.swiftTestCalls().count == stop.expectedTestCalls)
    }

    /// A changed FabricTestTime file selects FabricTestTime's self-tests alone, in the repetition pass alone: neither
    /// its importers nor a contention or serial pass. (The path is joined, not one literal: the test maps it and never
    /// reads it, which AffectedSelectionTests' oracle tells apart only that way.)
    @Test func changedFabricTestTimeFileSelectsOnlyItsSelfTests() async throws {
        // Arrange
        let paths = [["Sources", "FabricTestTime", "ManualClock.swift"].joined(separator: "/")]

        // Act
        let plan = try await AdmissionPlan.ofRepository(paths)

        // Assert
        #expect(plan.runs == [
            AdmissionPlan.Run(
                suite: "unit",
                repeat: #"^(?:FabricCoreTests\..*/(?:ManualTimeSourceTests)\.swift:|FabricCoreTests\..*/(?:TestWaitersTests)\.swift:"#
                    + #"|FabricCoreTests\..*/(?:ManualTimelineTests)\.swift:)"#,
                judged: nil),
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
        #expect(plan.runs.allSatisfy { $0.judged == nil })
    }

    /// A changed test file selects the enclosing suite of its tests and its file-scope test functions, and lists each
    /// test as new unless the merge base declares it; a test in a comment or string is no test, a helper file without
    /// tests selects nothing, an importer of a changed support module is not selected, and a support module without a
    /// declaration is refused.
    @Test func changedFilesSelectTheirEnclosingSuitesAndOnlyDeclaredSelfTests() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .mixed)

        // Act
        let plan = try await fixture.plan()

        // Assert
        #expect(plan.runs == [
            AdmissionPlan.Run(
                suite: "unit",
                repeat: #"^(?:FabricCoreTests\..*/(?:ClockSelfTests)\.swift:|RecorderBetaTests\.SharedNameTests(?:[/.]|$)|RecorderBetaTests\.loose\()"#,
                judged: #"^(?:RecorderBetaTests\.SharedNameTests(?:[/.]|$)|RecorderBetaTests\.loose\()"#),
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
        let piece = #"RecorderBetaTests\.SharedNameTests(?:[/.]|$)"#

        // Act
        let plan = try await fixture.plan()

        // Assert
        #expect(plan.runs == [AdmissionPlan.Run(suite: "unit", repeat: "^(?:\(piece))", judged: "^(?:\(piece))")])
        #expect(plan.tests.map { "\($0.name) \($0.new)" } == ["same true"])
        #expect(plan.refused.isEmpty && plan.notRun.isEmpty)
        #expect(plan.notes == [
            "\(AdmissionFixture.excludedFixture) is excluded from RecorderBetaTests by Package.swift: data for another test, "
                + "never compiled; not admitted",
        ])
    }

    /// A change holding an excluded fixture that declares tests is admitted when its real test passes every pass: no
    /// pass is asked to run the fixture's tests, so none is refused as not run.
    @Test func excludedFixtureDeclaringTestsLeavesTheAdmissionToTheRealTest() async throws {
        // Arrange
        let fixture = try await AdmissionFixture.make(change: .excludedFixture)
        let environment = try fixture.streams(
            repeat: AdmissionIteration.fast(20), contention: AdmissionIteration.fast(5), serial: AdmissionIteration.fast(3))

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
    /// a changed `Fabric*Testing` module without a self-tests line is refused like a `FabricTest*` one.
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
}

/// One iteration of the changed test in a stand-in stream.
enum AdmissionIteration {
    /// The test passes after `seconds` of its own.
    case passing(seconds: Double)
    /// The test records an expectation failure.
    case failing
    /// The test is skipped: a `testSkipped` event instead of its start and end.
    case skipped

    /// `count` iterations that pass in 10 ms each.
    static func fast(_ count: Int) -> [AdmissionIteration] {
        Array(repeating: .passing(seconds: 0.01), count: count)
    }
}

/// A pass that leaves the changed test unjudged or judges it refused, with the refusal admission gives for it.
enum AdmissionGap: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The contention pass's stream never names the test (no iteration, no `test` record).
    case missingFromTheContentionPass
    /// Every iteration of the serial pass skips the test.
    case skippedInTheSerialPass
    /// The serial pass's stream never names the test.
    case missingFromTheSerialPass
    /// The repetition pass ran 12 of its 20 iterations, all passing.
    case tooFewIterations
    /// The serial pass's median own duration is over the unit target.
    case slowInTheSerialPass

    /// The gaps without an allowlist entry: a pass missing the test and a skip.
    static let unlisted: [AdmissionGap] = [.missingFromTheContentionPass, .skippedInTheSerialPass]
    /// The gaps of a test that scripts/allow/L21.txt names and that runs, refused as they are without the entry.
    static let allowListed: [AdmissionGap] = [.missingFromTheSerialPass, .tooFewIterations, .slowInTheSerialPass]

    /// The case's name.
    var testDescription: String { rawValue }

    /// The repetition pass's iterations.
    var `repeat`: [AdmissionIteration] {
        self == .tooFewIterations ? AdmissionIteration.fast(12) : AdmissionIteration.fast(20)
    }

    /// The contention pass's iterations.
    var contention: [AdmissionIteration] {
        switch self {
        case .missingFromTheContentionPass: []
        case .skippedInTheSerialPass, .missingFromTheSerialPass, .tooFewIterations, .slowInTheSerialPass:
            AdmissionIteration.fast(5)
        }
    }

    /// The serial pass's iterations.
    var serial: [AdmissionIteration] {
        switch self {
        case .missingFromTheContentionPass, .tooFewIterations: AdmissionIteration.fast(3)
        case .skippedInTheSerialPass: Array(repeating: .skipped, count: 3)
        case .missingFromTheSerialPass: []
        case .slowInTheSerialPass: [.passing(seconds: 2), .passing(seconds: 0.1), .passing(seconds: 2)]
        }
    }

    /// The admission's one refusal.
    var refusal: String {
        switch self {
        case .missingFromTheContentionPass:
            "RecorderBetaTests/BetaTests.swift same (new): did not run in the contention pass of unit (disabled, or "
                + "outside the suite's selection)"
        case .skippedInTheSerialPass:
            "\(AdmissionFixture.beta): skipped in the serial pass of unit; a new or changed test must run"
        case .missingFromTheSerialPass:
            "RecorderBetaTests/BetaTests.swift same (new): did not run in the serial pass of unit (disabled, or "
                + "outside the suite's selection)"
        case .tooFewIterations: "\(AdmissionFixture.beta): ran 12 of 20 iterations in the repeat pass of unit"
        case .slowInTheSerialPass:
            "\(AdmissionFixture.beta): new test median 2.000 s over the unit target 1 s (serial pass of unit)"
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
            ["repeat", "contention", "serial"].map {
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
        case .callsSuite: [Self.run("calls", #"RecorderBetaTests\.VideoCallsTests(?:[/.]|$)"#)]
        case .wireBytesInAUnitTarget: [Self.run("locale", #"RecorderBetaTests\.EventWireBytesTests(?:[/.]|$)"#)]
        case .wireBytesInAnIntegrationTarget:
            [
                Self.run("integration", #"FabricIntegrationTests\.EventWireBytesTests(?:[/.]|$)"#),
                Self.run("locale", #"FabricIntegrationTests\.EventWireBytesTests(?:[/.]|$)"#),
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

    /// A run of `suite` whose passes all run `piece`.
    private static func run(_ suite: String, _ piece: String) -> AdmissionPlan.Run {
        AdmissionPlan.Run(suite: suite, repeat: "^(?:\(piece))", judged: "^(?:\(piece))")
    }
}

/// Serial-pass timings of a changed test, each with what admission makes of it.
enum SerialTiming: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Every iteration 2 s: over the unit target of 1 s, under its ceiling of 10 s.
    case overTargetUnderCeiling
    /// One iteration 12 s, over the unit ceiling.
    case oneIterationOverCeiling

    /// The case's name.
    var testDescription: String { rawValue }

    /// The serial pass's iterations.
    var iterations: [AdmissionIteration] {
        switch self {
        case .overTargetUnderCeiling: Array(repeating: .passing(seconds: 2), count: 3)
        case .oneIterationOverCeiling: [.passing(seconds: 0.1), .passing(seconds: 12), .passing(seconds: 0.1)]
        }
    }

    /// The runner's exit status.
    var expectedStatus: Int32 {
        switch self {
        case .overTargetUnderCeiling: 0
        case .oneIterationOverCeiling: 1
        }
    }

    /// How many CEILING failures the report lists.
    var ceilingBreaches: Int {
        switch self {
        case .overTargetUnderCeiling: 0
        case .oneIterationOverCeiling: 1
        }
    }
}

/// The step a gate run fails at.
enum GateStop: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `lint.sh --gate` fails.
    case lint
    /// The admission is refused (the new test's serial median is over its target).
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

    /// The serial pass's iterations.
    var serial: [AdmissionIteration] {
        switch self {
        case .lint: AdmissionIteration.fast(3)
        case .admission: Array(repeating: .passing(seconds: 2), count: 3)
        }
    }

    /// `swift test` calls before the gate stops: none after a failed lint, the three passes after a refusal.
    var expectedTestCalls: Int {
        switch self {
        case .lint: 0
        case .admission: 3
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
/// RecorderBetaTests (whose `Fixtures` folder the manifest excludes) and FabricIntegrationTests (run by `integration`).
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
          {"name": "FabricIntegrationTests", "type": "test", "dependencies": [], "path": null}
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

    /// The stand-ins' environment with each pass's stream: the Beta bundle repeated as each list describes (a pass
    /// without a list writes the repetition pass's stream), each pass's `swift test` exiting 1 when its stream holds a
    /// failing iteration and 0 otherwise, as the real one does.
    func streams(
        repeat repetition: [AdmissionIteration], contention: [AdmissionIteration]? = nil, serial: [AdmissionIteration]? = nil
    ) throws -> [String: String] {
        let bundle = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        var environment = standIns.environment
        let passes = [
            ("FAKE_SWIFT_EVENTS", "FAKE_SWIFT_TEST_STATUS", repetition),
            ("FAKE_SWIFT_CONTENTION_EVENTS", "FAKE_SWIFT_CONTENTION_STATUS", contention),
            ("FAKE_SWIFT_SERIAL_EVENTS", "FAKE_SWIFT_SERIAL_STATUS", serial),
        ]
        for (events, status, iterations) in passes {
            guard let iterations else { continue }
            let file = standIns.scratch.appending(path: "\(events).jsonl")
            try bundle.iterated(iterations).write(to: file)
            environment[events] = file.path(percentEncoded: false)
            environment[status] = iterations.contains { if case .failing = $0 { true } else { false } } ? "1" : "0"
        }
        return environment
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
        /// The repetition pass's pattern.
        let `repeat`: String
        /// The contention and serial passes' pattern, nil for self-tests alone.
        let judged: String?

        /// The run, for failure messages.
        var description: String { "\(suite): \(`repeat`) / \(judged ?? "-")" }
    }

    /// One test of a changed file.
    struct Test: Decodable {
        /// The function's name.
        let name: String
        /// Whether the merge base does not declare it.
        let new: Bool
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
    /// The repetition and serial arguments of a recorded `swift test` call, in order.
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
    /// The stream of a one-bundle run (the recorded Beta bundle) whose run repeats the bundle's suite and test once per
    /// iteration, with the iteration's number, each test lasting the iteration's seconds, a failing iteration
    /// recording an expectation failure and a skipped one a `testSkipped` event in place of the test's start and end,
    /// as `swift test --maximum-repetitions` writes it. Without iterations the stream never names the test (no `test`
    /// record of a function), as a run that filtered it out writes it.
    func iterated(_ iterations: [AdmissionIteration]) throws -> EventStream {
        let records = try lines.map(Self.decode)
        guard let started = records.firstIndex(where: { $0.payloadKind == "runStarted" }),
            let ended = records.lastIndex(where: { $0.payloadKind == "runEnded" }), started < ended,
            let origin = records[started].instant
        else {
            throw ToolingError.scratchSetupFailed("the stream holds no run to repeat")
        }
        var result = iterations.isEmpty
            ? zip(lines[...started], records[...started]).filter { $0.1.payloadKind != "function" }.map(\.0)
            : Array(lines[...started])
        var clock = origin
        for (offset, iteration) in iterations.enumerated() {
            for record in records[(started + 1)..<ended] {
                var payload = record.json["payload"] as? [String: Any] ?? [:]
                let isFunction = payload["iteration"] != nil
                if isFunction {
                    payload["iteration"] = offset + 1
                }
                if isFunction, case .skipped = iteration {
                    guard record.payloadKind == "testStarted" else {
                        continue
                    }
                    payload["kind"] = "testSkipped"
                    payload["messages"] = [["symbol": "skip", "text": "Test same() skipped."]]
                }
                if record.payloadKind == "testEnded" && isFunction, case .passing(let seconds) = iteration {
                    clock += seconds
                } else {
                    clock += 0.001
                }
                payload["instant"] = ["absolute": clock, "since1970": clock]
                var copy = record
                copy.json["payload"] = payload
                result.append(try copy.serialized())
                if record.payloadKind == "testStarted" && isFunction, case .failing = iteration {
                    let issue: [String: Any] = [
                        "kind": "issueRecorded", "testID": payload["testID"] ?? "", "iteration": offset + 1,
                        "instant": ["absolute": clock, "since1970": clock], "messages": [],
                        "issue": ["isKnown": false, "isFailure": true, "severity": "error"],
                    ]
                    result.append(try EventRecord(json: ["kind": "event", "version": "6.4.0", "payload": issue]).serialized())
                }
            }
        }
        var last = records[ended]
        var payload = last.json["payload"] as? [String: Any] ?? [:]
        payload["instant"] = ["absolute": clock + 0.001, "since1970": clock + 0.001]
        last.json["payload"] = payload
        result.append(try last.serialized())
        return EventStream(lines: result + lines[(ended + 1)...])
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
