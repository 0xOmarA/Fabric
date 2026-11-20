import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-report.py` judges a run from Swift Testing's event streams (run-17 package E-REPORT): the streams are
/// the ones recorded in `Fixtures/events` with this toolchain, or derived from them the way a crash, a delay or a
/// failure changes a stream, so the parser is pinned to the format `swift test` really writes.
@Suite(.scratchDirectory)
struct RunnerReportTests {
    /// Tests that share a name across suites of one module and across modules (`SharedNameTests/same()` in both
    /// recorder modules, `OtherSuiteTests/same()`) are three tests: a failure of one is reported for it alone.
    @Test func sameNamesInOtherSuitesAndModulesStaySeparateTests() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").recordingFailure(of: "RecorderBetaTests.SharedNameTests/same()")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])
        let same = judged.report.tests.filter { $0.id.hasSuffix("/same()") }

        // Assert
        #expect(judged.status == 1)
        #expect(same.map(\.id).sorted() == [
            "RecorderAlphaTests.OtherSuiteTests/same()", "RecorderAlphaTests.SharedNameTests/same()",
            "RecorderBetaTests.SharedNameTests/same()",
        ])
        #expect(same.filter { $0.outcome == "failed" }.map(\.id) == ["RecorderBetaTests.SharedNameTests/same()"])
        #expect(judged.report.failures.contains { $0.hasPrefix("FAILED RecorderBetaTests.SharedNameTests/same() ") })
        #expect(!judged.report.failures.contains { $0.hasPrefix("FAILED RecorderAlphaTests.SharedNameTests/same() ") })
    }

    /// The cases of a parameterized test run in parallel and interleave; the report pairs them by case ID and
    /// fails the test for the one failing case (value 2), with the other two passed.
    @Test func parameterizedCasesArePairedByCaseIDAndTheFailingCaseFailsTheTest() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 1, stream: stream)])
        let cases = judged.report.tests.first { $0.id == "RecorderAlphaTests.OutcomeTests/cases(value:)" }

        // Assert
        #expect(judged.status == 1)
        #expect(cases?.outcome == "failed")
        #expect(cases?.cases.map(\.case) == ["1", "2", "3"])
        #expect(cases?.cases.map(\.outcome) == ["passed", "failed", "passed"])
        #expect(cases?.cases.allSatisfy { $0.seconds != nil } == true)
    }

    /// Every outcome of the recorded run is derived from its events: a known issue passes, a disabled test is
    /// skipped, an expectation failure fails, and a stream without the experimental case IDs still fails the
    /// parameterized test whose case failed.
    @Test(arguments: ["recorded-parallel", "recorded-stable"])
    func outcomesOfTheRecordedRunFollowTheirEvents(fixture: String) async throws {
        // Arrange
        let stream = try EventStream.recorded(fixture)

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 1, stream: stream)])
        let outcomes = Dictionary(uniqueKeysWithValues: judged.report.tests.map { ($0.id, $0.outcome) })

        // Assert
        #expect(outcomes == [
            "RecorderAlphaTests.OutcomeTests/cases(value:)": "failed", "RecorderAlphaTests.OutcomeTests/fails()": "failed",
            "RecorderAlphaTests.OutcomeTests/skipped()": "skipped", "RecorderAlphaTests.OutcomeTests/knownIssue()": "passed",
            "RecorderAlphaTests.OutcomeTests/crashes()": "passed", "RecorderAlphaTests.OtherSuiteTests/same()": "passed",
            "RecorderAlphaTests.SharedNameTests/same()": "passed", "RecorderBetaTests.SharedNameTests/same()": "passed",
        ])
    }

    /// With the allow-list (`--expected-skips`, which scripts/test.sh always gives), a skipped test is "not run", never
    /// passed: one the list names carries the list's reason and fails nothing, one the list does not name fails the run
    /// by its name. The recorded run fails anyway (its `fails()`), so the failures are read, not the status.
    @Test func skippedTestIsNotRunAndFailsTheRunUnlessTheListNamesIt() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-stable")
        let skipped = "RecorderAlphaTests.OutcomeTests/skipped()"
        let call = ReportRun.Call(label: "unit", status: 1, stream: stream)

        // Act
        let allowed = try await ReportRun.judge(mode: .run, streams: [call], expectedSkips: "# why each test does not run\n\(skipped)\tit needs the owner\n")
        let unlisted = try await ReportRun.judge(mode: .run, streams: [call], expectedSkips: "RecorderAlphaTests.OutcomeTests/other()\tanother reason\n")

        // Assert
        let named = allowed.report.tests.first { $0.id == skipped }
        #expect(named?.outcome == "not run")
        #expect(named?.notRunBecause == "it needs the owner")
        #expect(!allowed.report.failures.contains { $0.hasPrefix("NOT RUN") })
        #expect(allowed.markdown.contains("- `\(skipped)` (unit): it needs the owner"))
        #expect(unlisted.report.tests.first { $0.id == skipped }?.outcome == "not run")
        #expect(unlisted.report.failures.contains(
            "NOT RUN \(skipped) (unit): skipped, and scripts/expected-skips.txt does not name it; make it run, or add it there with the reason it cannot"))
        #expect(unlisted.markdown.contains("- `\(skipped)` (unit): NOT ALLOWED"))
    }

    /// An allow-list line without its reason, or a test named twice, leaves the run unjudged (exit 2), so no entry
    /// allows a skip without saying why.
    @Test(arguments: ["RecorderAlphaTests.OutcomeTests/skipped()\n", "A/a()\tone\nA/a()\ttwo\n"])
    func allowListWithoutAReasonOrWithATestTwiceIsRefused(list: String) async throws {
        // Arrange
        let call = ReportRun.Call(label: "unit", status: 1, stream: try EventStream.recorded("recorded-stable"))

        // Act
        let refused = await #expect(throws: ToolingError.self) {
            try await ReportRun.judge(mode: .run, streams: [call], expectedSkips: list)
        }

        // Assert
        #expect(refused != nil)
    }

    /// A process that dies inside a test (here inside `crashes()`, as the recorder's crash run does) leaves a stream
    /// whose started tests never end: they are unfinished work items and the run fails, while the bundle that ended
    /// before keeps its outcomes.
    @Test func crashMidRunLeavesItsStartedTestsUnfinishedAndFailsTheRun() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel")
            .cutAfter(kind: "testStarted", of: "RecorderAlphaTests.OutcomeTests/crashes()")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 134, stream: stream)])
        let outcomes = Dictionary(uniqueKeysWithValues: judged.report.tests.map { ($0.id, $0.outcome) })

        // Assert
        #expect(judged.status == 1)
        #expect(outcomes["RecorderAlphaTests.OutcomeTests/crashes()"] == "unfinished")
        #expect(outcomes["RecorderBetaTests.SharedNameTests/same()"] == "passed")
        #expect(judged.report.failures.contains(
            "unit: the test process ended before the run finished: 4 tests started and not ended "
                + "(RecorderAlphaTests.OutcomeTests/cases(value:), RecorderAlphaTests.OutcomeTests/crashes(), "
                + "RecorderAlphaTests.OutcomeTests/fails(), RecorderAlphaTests.SharedNameTests/same()); "
                + "1 of 2 test runs started and never ended"))
        #expect(judged.workItems.contains { $0.kind == "unfinished" && $0.testID == "RecorderAlphaTests.OutcomeTests/crashes()" })
    }

    /// SwiftPM writes no stream at all when a test process crashes (the recorder's crash run shows it), so a call
    /// without a stream fails the run, whatever its exit status.
    @Test(arguments: [Int32(0), Int32(1)])
    func callWithoutAStreamFailsTheRun(status: Int32) async throws {
        // Arrange
        let missing = try Tooling.makeScratchDirectory().appending(path: "never-written.jsonl")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: status, file: missing)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures.contains { $0.hasPrefix("unit: no event stream: swift test exited \(status) without writing") })
    }

    /// An empty stream from a call that exited 0 is a hollow pass: nothing vouches for its tests, so it fails.
    @Test func emptyStreamWithExitZeroFails() async throws {
        // Arrange
        let stream = EventStream(lines: [])

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == [
            "unit: the event stream holds no run although swift test exited 0: nothing vouches for its tests"
        ])
    }

    /// A filtered call that matched no test still writes its runs (one per bundle), each ended: it passes, so the
    /// empty-stream rule never fails a narrow `--filter` run.
    @Test func streamOfACallThatMatchedNothingPasses() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-no-match")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 0, "\(judged.report.failures)")
        #expect(judged.report.tests.isEmpty)
    }

    /// In a parallel run a test's duration includes the time it waited for the others, so a test that took two
    /// minutes there is reported as queue-inclusive and fails nothing.
    @Test func slowTestInAParallelStreamDoesNotFail() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 120)

        // Act
        let judged = try await ReportRun.judge(
            mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)], classes: ReportRun.recorderClasses)
        let same = judged.report.tests.first { $0.id == "RecorderBetaTests.SharedNameTests/same()" }

        // Assert
        #expect(judged.status == 0, "\(judged.report.failures)")
        #expect((same?.seconds ?? 0) >= 120)
        #expect(same?.secondsAre == "queue-inclusive")
        #expect(judged.workItems.isEmpty)
        #expect(judged.markdown.contains("queue-inclusive"))
    }

    /// In a cost run each test's duration is its own: two minutes is over the unit ceiling of 10 s, so the cost run
    /// fails and lists a slow work item.
    @Test func slowTestInACostStreamFailsAndBecomesASlowWorkItem() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 120)

        // Act
        let judged = try await ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)], classes: ReportRun.recorderClasses)

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures.contains { $0.hasPrefix("CEILING RecorderBetaTests.SharedNameTests/same() (cost-unit): 120.") })
        #expect(judged.workItems.map(\.kind) == ["slow"])
        #expect(judged.workItems.first?.breach == "ceiling")
        #expect((judged.workItems.first?.observedSeconds ?? 0) >= 120)
    }

    /// A cost run's test over its class target but under its ceiling is a slow work item and fails nothing.
    @Test func costTestOverTargetUnderCeilingIsASlowWorkItemOnly() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 4)

        // Act
        let judged = try await ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)], classes: ReportRun.recorderClasses)

        // Assert
        #expect(judged.status == 0, "\(judged.report.failures)")
        #expect(judged.workItems.map(\.kind) == ["slow"])
        #expect(judged.workItems.first?.breach == "target")
    }

    /// A process killed right after its run started leaves tests the stream discovered (their `test` records) and
    /// never started: each is unfinished and an unfinished work item, never passed, while the bundle that ended
    /// before keeps its outcome.
    @Test func discoveredTestThatNeverStartedIsUnfinished() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").cutAfterRunStarted(ofBundle: "RecorderAlphaTests")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 137, stream: stream)])
        let outcomes = Dictionary(uniqueKeysWithValues: judged.report.tests.map { ($0.id, $0.outcome) })

        // Assert
        let alpha = [
            "RecorderAlphaTests.OutcomeTests/cases(value:)", "RecorderAlphaTests.OutcomeTests/fails()",
            "RecorderAlphaTests.OutcomeTests/skipped()", "RecorderAlphaTests.OutcomeTests/knownIssue()",
            "RecorderAlphaTests.OutcomeTests/crashes()", "RecorderAlphaTests.OtherSuiteTests/same()",
            "RecorderAlphaTests.SharedNameTests/same()",
        ]
        #expect(judged.status == 1)
        #expect(outcomes == Dictionary(uniqueKeysWithValues: alpha.map { ($0, "unfinished") } + [
            ("RecorderBetaTests.SharedNameTests/same()", "passed")
        ]))
        #expect(judged.workItems.filter { $0.kind == "unfinished" }.map(\.testID).sorted() == alpha.sorted())
    }

    /// A suite whose started event no ended event answers (the process died between its last test and the suite's
    /// end) fails the run although every test of it passed and the run itself ended.
    @Test func suiteThatStartedAndNeverEndedFailsTheRun() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .droppingEnd(of: "RecorderBetaTests.SharedNameTests")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == ["unit: the suite RecorderBetaTests.SharedNameTests started and never ended"])
        #expect(judged.report.tests.map(\.outcome) == ["passed"])
    }

    /// A stream line that is not an event-stream record (text a crashing process wrote half of, or JSON without a
    /// payload) means the stream cannot vouch for the call: the run fails naming the line, and the rest is still read.
    @Test(arguments: ["{\"kind\":\"event\",\"payload\":{\"instant\":", "{\"kind\":\"event\",\"version\":\"6.4.0\"}"])
    func unreadableStreamLineFailsTheRun(line: String) async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests").inserting(line, at: 2)

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == ["unit: line 3 of the event stream is not an event-stream record"])
        #expect(judged.report.tests.map(\.outcome) == ["passed"])
    }

    /// An xUnit report that names more failed tests than the call's stream shows the stream lost events: the run
    /// fails although every test in the stream passed and `swift test` exited 0.
    @Test func xUnitReportNamingMoreFailuresThanTheStreamFailsTheRun() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let xunit = """
            <?xml version="1.0" encoding="UTF-8"?>
            <testsuites><testsuite name="TestResults" errors="0" tests="1" failures="1" skipped="0" time="0.01">\
            <testcase classname="RecorderBetaTests.SharedNameTests" name="same()" time="0.01">\
            <failure message="Expectation failed" /></testcase></testsuite></testsuites>

            """

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream, xunit: xunit)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == ["unit: the xUnit report names 1 failed tests, the event stream 0"])
    }

    /// A cost run measuring a test of a module that no row of the class file covers fails, naming the test: a
    /// target added without its class row can never pass `cost` unjudged.
    @Test func costTestThatNoClassRowCoversFailsTheRun() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")

        // Act
        let judged = try await ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)],
            classes: "class unit 1 10\nRecorderAlphaTests unit\n")

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == [
            "UNCLASSIFIED RecorderBetaTests.SharedNameTests/same() (cost-unit): no row of scripts/test-classes.txt covers it"
        ])
    }

    /// A call that exited non-zero fails the run although every test its stream holds passed: the stream may
    /// miss what made the process fail, so the exit status is a failure rule of its own.
    @Test func callThatExitedNonZeroWithEveryTestPassedFailsTheRun() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 1, stream: stream)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == ["unit: swift test exited 1"])
        #expect(judged.report.tests.map(\.outcome) == ["passed"])
    }

    /// An issue that counts as a failure and belongs to no test (recorded with no test ID, or against a suite)
    /// fails the run although every test passed and the call exited 0.
    @Test(arguments: [LooseIssue.withoutATestID, .againstASuite])
    func issueRecordedOutsideAnyTestFailsTheRun(issue: LooseIssue) async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .recordingIssue(afterStartOf: "RecorderBetaTests.SharedNameTests", testID: issue.testID)

        // Act
        let judged = try await ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == ["unit: an issue outside any test: \(issue.reported)"])
        #expect(judged.report.tests.map(\.outcome) == ["passed"])
    }

    /// A `Module.Suite` row decides over its module's row however the file orders them: a cost test of 20 s whose
    /// suite is classed `calls` (ceiling 60 s) passes although its module is classed `unit` (ceiling 10 s).
    /// Both row orders run, so neither a first-match nor a last-match rule passes.
    @Test(arguments: ClassRowOrder.allCases)
    func costTestIsJudgedByItsLongestClassPrefix(order: ClassRowOrder) async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 20)

        // Act
        let judged = try await ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)], classes: order.classes)

        // Assert
        #expect(judged.status == 0, "\(judged.report.failures)")
        #expect(judged.report.tests.map(\.class) == ["calls"])
        #expect(judged.workItems.isEmpty)
    }

    /// A cost run measures each case of a parameterized test on its own: case 3 of `cases(value:)` taking 20 s is
    /// over the unit ceiling and is named as the slow unit, while its quick cases 1 and 2 are no work items.
    @Test func costMeasuresEachCaseOfAParameterizedTestOnItsOwn() async throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderAlphaTests")
            .delayingCaseEnd(of: "RecorderAlphaTests.OutcomeTests/cases(value:)", caseNamed: "3", bySeconds: 20)

        // Act
        let judged = try await ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)], classes: ReportRun.recorderClasses)
        let slow = judged.workItems.filter { $0.kind == "slow" }

        // Assert
        #expect(judged.status == 1)
        #expect(slow.map(\.testID) == ["RecorderAlphaTests.OutcomeTests/cases(value:)"])
        #expect(slow.map(\.unit) == ["case 3"])
        #expect(slow.first?.breach == "ceiling")
        #expect(judged.report.failures.contains { $0.hasPrefix("CEILING RecorderAlphaTests.OutcomeTests/cases(value:) case 3 (cost-unit): 20.") })
    }

    /// Every test target of Package.swift has a module row in scripts/test-classes.txt, so `cost` classifies every
    /// test, and every module row names a test target that exists.
    @Test func everyTestTargetHasAClassAndEveryClassRowATarget() throws {
        // Arrange
        let manifest = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Package.swift"), encoding: .utf8)
        let folders = try FileManager.default.contentsOfDirectory(atPath: Tooling.repositoryRoot.appending(path: "Tests").path())
        let classes = try String(contentsOf: Tooling.script("test-classes.txt"), encoding: .utf8)

        // Act
        let named = manifest.matches(of: /testTarget\(\s*"([A-Za-z]+)"/).map { String($0.output.1) }
        let targets = Set(named + folders.filter { $0.hasPrefix("Fabric") && $0.hasSuffix("Tests") })
        let rows: [[Substring]] = classes.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: " ") }
        let prefixes: [Substring] = rows.filter { $0.count == 2 && $0[0] != "class" }.map { $0[0] }
        let modules = Set(prefixes.map { String($0.split(separator: ".").first ?? "") })

        // Assert
        #expect(targets.contains("FabricPlatformChecks") && targets.contains("FabricToolingTests"))
        #expect(targets.subtracting(modules).sorted() == [])
        #expect(modules.subtracting(targets).sorted() == [])
    }
}

/// `scripts/test.sh` hands every `swift test` call an event stream and an xUnit report, and its exit status and
/// reports follow scripts/test-report.py's judgement of them (the stand-in `swift` writes the streams).
@Suite(.scratchDirectory)
struct RunnerEventStreamTests {
    /// Each `swift test` call of a run (the locale suite makes three) gets a stream and an xUnit report of its own in
    /// the run folder, and the run writes its own reports even when an enclosing run has a report destination.
    @Test func everySwiftTestCallGetsItsOwnStreamAndXUnitReport() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let enclosing = try Tooling.makeScratchDirectory()
        let enclosingReport = enclosing.appending(path: "test-report.md")
        let enclosingContents = "Enclosing run report\n"
        try enclosingContents.write(to: enclosingReport, atomically: true, encoding: .utf8)
        var inherited = ProcessInfo.processInfo.environment
        inherited["FABRIC_TEST_REPORT_DIR"] = enclosing.path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["locale"], environment: repository.environment, inheriting: inherited)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let streams = calls.compactMap { $0.word(after: "--event-stream-output-path") }
        let reports = calls.compactMap { $0.word(after: "--xunit-output") }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(calls.count == 3)
        #expect(Set(streams).count == 3 && streams.allSatisfy { $0.hasSuffix(".jsonl") })
        #expect(Set(reports).count == 3 && reports.allSatisfy { $0.hasSuffix(".xml") })
        #expect(FileManager.default.fileExists(atPath: repository.repositoryRoot.appending(path: "build/test-report.md").path()))
        #expect(FileManager.default.fileExists(atPath: repository.repositoryRoot.appending(path: "build/test-work-items.json").path()))
        #expect(try String(contentsOf: enclosingReport, encoding: .utf8) == enclosingContents)
        #expect(!FileManager.default.fileExists(atPath: enclosing.appending(path: "test-work-items.json").path()))
    }

    /// Every `swift test` call, of an ordinary run and of a cost run alike, gets
    /// `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1`: without it a real stream carries no case IDs, so cases that
    /// run in parallel could not be paired and `cost` could not measure each case.
    @Test(arguments: [["locale"], ["cost", "unit"]])
    func everySwiftTestCallEnablesTheCaseFieldsOfTheStream(arguments: [String]) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: arguments, environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let fields = try repository.lines(of: repository.eventFieldsLog)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(!calls.isEmpty)
        #expect(fields == Array(repeating: "1", count: calls.count))
    }

    /// `cost` without a suite measures every suite of `all` but lint, each serially and labelled as a cost call.
    @Test func costWithoutASuiteMeasuresEverySuiteOfAll() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["cost"], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let streams = calls.compactMap { $0.word(after: "--event-stream-output-path") }.map { URL(filePath: $0).lastPathComponent }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(streams == [
            "events-cost-unit.jsonl", "events-cost-integration.jsonl", "events-cost-interop.jsonl",
            "events-cost-calls.jsonl", "events-cost-system.jsonl", "events-cost-ui.jsonl",
            "events-cost-locale-tr_TR.jsonl", "events-cost-locale-ar_EG.jsonl", "events-cost-locale-fa_IR.jsonl",
        ])
        #expect(calls.allSatisfy { $0.contains("--no-parallel") })
    }

    /// A stream holding a failed test fails the run even when `swift test` exited 0, and a call that wrote no
    /// stream fails it too: the console and the exit status alone never pass a run.
    @Test(arguments: [StreamCase.failedTest, .noStream, .emptyStream])
    func runFailsOnTheStreamEvenWhenSwiftExitedZero(stream: StreamCase) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let events = try stream.events(in: repository.scratch)

        // Act
        let result = try await Tooling.run(
            repository.runner, arguments: ["unit"], environment: repository.environment.merging(["FAKE_SWIFT_EVENTS": events]) { _, new in new })

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test-report: \(stream.reason)"))
    }

    /// `cost` runs the suite serially and fails on a test over its ceiling, writing the slow work item; the same
    /// stream from an ordinary `unit` run, which runs in parallel, passes.
    @Test func costRunsSeriallyAndFailsOnACeilingThatAParallelRunIgnores() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try repository.classify("RecorderBetaTests", as: "unit")
        let slow = repository.scratch.appending(path: "slow.jsonl")
        try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 120).write(to: slow)
        let environment = repository.environment.merging(["FAKE_SWIFT_EVENTS": slow.path(percentEncoded: false)]) { _, new in new }

        // Act
        let parallel = try await Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let parallelCalls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let cost = try await Tooling.run(repository.runner, arguments: ["cost", "unit"], environment: environment)
        let costCalls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }.dropFirst(parallelCalls.count)
        let items = try JSONDecoder().decode(
            [WorkItem].self, from: Data(contentsOf: repository.repositoryRoot.appending(path: "build/test-work-items.json")))

        // Assert
        #expect(parallel.status == 0, "\(parallel.standardError)")
        #expect(parallelCalls.allSatisfy { !$0.contains("--no-parallel") })
        #expect(cost.status == 1)
        #expect(costCalls.count == 1 && costCalls.allSatisfy { $0.contains("--no-parallel") && $0.contains("events-cost-unit.jsonl") })
        #expect(cost.standardError.contains("test-report: CEILING RecorderBetaTests.SharedNameTests/same() (cost-unit)"))
        #expect(items.map(\.kind) == ["slow"] && items.first?.breach == "ceiling")
    }
}

/// A stream the stand-in `swift test` writes for a run that must fail, and the report line that names why.
enum StreamCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The recorded Beta bundle with an issue recorded for its test.
    case failedTest
    /// No stream at all, as SwiftPM leaves after a crash.
    case noStream
    /// A stream with nothing in it.
    case emptyStream

    /// The case's name.
    var testDescription: String { rawValue }

    /// The start of the runner's report line that names the failure.
    var reason: String {
        switch self {
        case .failedTest: "FAILED RecorderBetaTests.SharedNameTests/same() (unit)"
        case .noStream: "unit: no event stream: swift test exited 0 without writing"
        case .emptyStream: "unit: the event stream holds no run although swift test exited 0"
        }
    }

    /// The `FAKE_SWIFT_EVENTS` value: a stream file written into `folder`, or `none`.
    func events(in folder: URL) throws -> String {
        let file = folder.appending(path: "\(rawValue).jsonl")
        switch self {
        case .failedTest:
            try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
                .recordingFailure(of: "RecorderBetaTests.SharedNameTests/same()").write(to: file)
        case .noStream:
            return "none"
        case .emptyStream:
            try EventStream(lines: []).write(to: file)
        }
        return file.path(percentEncoded: false)
    }
}

/// Where an issue that belongs to no test is recorded, and how the report names it.
enum LooseIssue: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// An issue event that carries no test ID.
    case withoutATestID
    /// An issue event that carries the ID of the suite `RecorderBetaTests.SharedNameTests`.
    case againstASuite

    /// The case's name.
    var testDescription: String { rawValue }

    /// The test ID the issue event carries, if any.
    var testID: String? {
        switch self {
        case .withoutATestID: nil
        case .againstASuite: "RecorderBetaTests.SharedNameTests"
        }
    }

    /// How the report's failure line names the issue (the event carries no source location).
    var reported: String {
        switch self {
        case .withoutATestID: "issue at an unknown place"
        case .againstASuite: "RecorderBetaTests.SharedNameTests: issue at an unknown place"
        }
    }
}

/// The order in which a classes file lists a module's row and its suite's row, so a test of the longest-prefix
/// rule fails under a first-match rule (module row first) and under a last-match rule (suite row first).
enum ClassRowOrder: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The `RecorderBetaTests unit` row comes before the `RecorderBetaTests.SharedNameTests calls` row.
    case moduleRowFirst
    /// The `RecorderBetaTests.SharedNameTests calls` row comes before the `RecorderBetaTests unit` row.
    case suiteRowFirst

    /// The case's name.
    var testDescription: String { rawValue }

    /// The classes file: the `unit` (ceiling 10 s) and `calls` (ceiling 60 s) classes, then the module's and the
    /// suite's rows in this order.
    var classes: String {
        let module = "RecorderBetaTests unit"
        let suite = "RecorderBetaTests.SharedNameTests calls"
        let rows = switch self {
        case .moduleRowFirst: [module, suite]
        case .suiteRowFirst: [suite, module]
        }
        return (["class unit 1 10", "class calls 30 60"] + rows).joined(separator: "\n") + "\n"
    }
}

/// An event stream as JSON lines: one recorded in `Fixtures/events`, or one derived from it the way a crash, a delay
/// or a failure changes what `swift test` writes.
struct EventStream {
    /// The stream's lines, one JSON record each.
    let lines: [String]

    /// The recorded fixture `name` (without `.jsonl`).
    static func recorded(_ name: String) throws -> EventStream {
        let url = Tooling.repositoryRoot.appending(path: "Tests/FabricToolingTests/Fixtures/events/\(name).jsonl")
        return EventStream(lines: try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init))
    }

    /// The stream of one bundle: SwiftPM writes each bundle's `test` records, then its run from `runStarted` to
    /// `runEnded`, one bundle after another.
    func onlyBundle(of module: String) throws -> EventStream {
        var bundles: [[String]] = [[]]
        for line in lines {
            bundles[bundles.count - 1].append(line)
            if try Self.object(line).payloadKind == "runEnded" {
                bundles.append([])
            }
        }
        let bundle = try bundles.first { try $0.contains { try Self.object($0).testID?.hasPrefix(module + ".") == true } }
        return EventStream(lines: bundle ?? [])
    }

    /// The stream as the process wrote it up to and including the first `kind` event of the function `identity`,
    /// as if the process died right there.
    func cutAfter(kind: String, of identity: String) throws -> EventStream {
        let index = try lines.firstIndex { line in
            let record = try Self.object(line)
            return record.payloadKind == kind && record.testID?.hasPrefix(identity + "/") == true
        }
        return EventStream(lines: Array(lines.prefix(through: index ?? lines.count - 1)))
    }

    /// The stream with every event from the function `identity`'s first `testEnded` on moved `seconds` later, as if
    /// that test had taken that much longer.
    func delayingEnd(of identity: String, bySeconds seconds: Double) throws -> EventStream {
        var delayed = false
        return EventStream(lines: try lines.map { line in
            var record = try Self.object(line)
            if record.payloadKind == "testEnded" && record.testID?.hasPrefix(identity + "/") == true {
                delayed = true
            }
            guard delayed, var payload = record.json["payload"] as? [String: Any],
                var instant = payload["instant"] as? [String: Any], let absolute = instant["absolute"] as? Double
            else {
                return line
            }
            instant["absolute"] = absolute + seconds
            payload["instant"] = instant
            record.json["payload"] = payload
            return try record.serialized()
        })
    }

    /// The stream with the function `identity`'s events from the `testCaseEnded` event of its case displayed as
    /// `name` on moved `seconds` later, as if that case alone had taken that much longer; the tests running beside
    /// it keep their instants.
    func delayingCaseEnd(of identity: String, caseNamed name: String, bySeconds seconds: Double) throws -> EventStream {
        var delayed = false
        return EventStream(lines: try lines.map { line in
            var record = try Self.object(line)
            let ofTheTest = record.testID?.hasPrefix(identity + "/") == true
            if record.payloadKind == "testCaseEnded" && ofTheTest && record.caseName == name {
                delayed = true
            }
            guard delayed, ofTheTest, var payload = record.json["payload"] as? [String: Any],
                var instant = payload["instant"] as? [String: Any], let absolute = instant["absolute"] as? Double
            else {
                return line
            }
            instant["absolute"] = absolute + seconds
            payload["instant"] = instant
            record.json["payload"] = payload
            return try record.serialized()
        })
    }

    /// The stream with an issue that counts as a failure recorded right after the suite or function whose test ID is
    /// exactly `started` started; the issue's event carries `testID`, or no test ID when it is nil.
    func recordingIssue(afterStartOf started: String, testID: String?) throws -> EventStream {
        var result: [String] = []
        for line in lines {
            result.append(line)
            let record = try Self.object(line)
            guard record.payloadKind == "testStarted", record.testID == started,
                let payload = record.json["payload"] as? [String: Any]
            else {
                continue
            }
            var issue: [String: Any] = [
                "kind": "issueRecorded", "instant": payload["instant"] ?? [:], "messages": [],
                "issue": ["isKnown": false, "isFailure": true, "severity": "error"],
            ]
            if let testID {
                issue["testID"] = testID
            }
            result.append(try EventRecord(json: ["kind": "event", "version": "6.4.0", "payload": issue]).serialized())
        }
        return EventStream(lines: result)
    }

    /// The stream with an expectation failure recorded for the function `identity` right after it started.
    func recordingFailure(of identity: String) throws -> EventStream {
        var result: [String] = []
        for line in lines {
            result.append(line)
            let record = try Self.object(line)
            guard record.payloadKind == "testStarted", let testID = record.testID, testID.hasPrefix(identity + "/"),
                let payload = record.json["payload"] as? [String: Any]
            else {
                continue
            }
            let issue: [String: Any] = [
                "kind": "event", "version": "6.4.0",
                "payload": [
                    "kind": "issueRecorded", "testID": testID, "iteration": payload["iteration"] ?? 1,
                    "instant": payload["instant"] ?? [:], "messages": [],
                    "issue": ["isKnown": false, "isFailure": true, "severity": "error"],
                ] as [String: Any],
            ]
            result.append(try EventRecord(json: issue).serialized())
        }
        return EventStream(lines: result)
    }

    /// The stream as the process wrote it up to and including the `runStarted` event of the bundle whose `test`
    /// records describe `module`'s tests, as if the process died before any of them started.
    func cutAfterRunStarted(ofBundle module: String) throws -> EventStream {
        let described = try lines.firstIndex { try Self.object($0).testID?.hasPrefix(module + ".") == true } ?? lines.count
        let started = try lines.indices.first { index in
            try index > described && Self.object(lines[index]).payloadKind == "runStarted"
        }
        return EventStream(lines: Array(lines.prefix(through: started ?? lines.count - 1)))
    }

    /// The stream without the `testEnded` event of the suite or function whose test ID is exactly `id`.
    func droppingEnd(of id: String) throws -> EventStream {
        EventStream(lines: try lines.filter { line in
            let record = try Self.object(line)
            return !(record.payloadKind == "testEnded" && record.testID == id)
        })
    }

    /// The stream with `line` inserted before its line at `index` (zero-based).
    func inserting(_ line: String, at index: Int) -> EventStream {
        var result = lines
        result.insert(line, at: min(index, result.count))
        return EventStream(lines: result)
    }

    /// Writes the stream to `url`.
    func write(to url: URL) throws {
        try lines.map { $0 + "\n" }.joined().write(to: url, atomically: true, encoding: .utf8)
    }

    /// One line parsed.
    private static func object(_ line: String) throws -> EventRecord {
        guard let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw ToolingError.scratchSetupFailed("a fixture line is not a JSON object: \(line)")
        }
        return EventRecord(json: json)
    }
}

/// One record of an event stream, as JSON.
struct EventRecord {
    /// The record.
    var json: [String: Any]

    /// The payload's kind (`runStarted`, `testStarted`, ...); for a `test` record, the test's kind.
    var payloadKind: String? { (json["payload"] as? [String: Any])?["kind"] as? String }

    /// The test an event belongs to, or the ID a `test` record describes.
    var testID: String? {
        let payload = json["payload"] as? [String: Any]
        return (payload?["testID"] as? String) ?? (payload?["id"] as? String)
    }

    /// The display name of the parameterized case an event belongs to, if any.
    var caseName: String? {
        ((json["payload"] as? [String: Any])?["_testCase"] as? [String: Any])?["displayName"] as? String
    }

    /// The record as one JSON line.
    func serialized() throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), as: UTF8.self)
    }
}

/// One run of scripts/test-report.py over streams written into a scratch folder, and what it produced.
struct ReportRun {
    /// The report's mode.
    enum Mode: String {
        /// An ordinary, parallel run.
        case run
        /// A serial `cost` run.
        case cost
    }

    /// One manifest line: a `swift test` call's label, exit status and stream.
    struct Call {
        /// The call's label.
        let label: String
        /// Its exit status.
        let status: Int32
        /// The stream file the manifest names.
        let file: URL?
        /// The stream to write there first, if any.
        let stream: EventStream?
        /// The Swift Testing xUnit report to write where SwiftPM writes it (`<xUnit path>-swift-testing.xml`), if any.
        let xunit: String?

        /// A call whose stream, and xUnit report when given, are written before the report runs.
        init(label: String, status: Int32, stream: EventStream, xunit: String? = nil) {
            self.label = label
            self.status = status
            self.file = nil
            self.stream = stream
            self.xunit = xunit
        }

        /// A call whose manifest names `file`, which may not exist.
        init(label: String, status: Int32, file: URL) {
            self.label = label
            self.status = status
            self.file = file
            self.stream = nil
            self.xunit = nil
        }
    }

    /// The class file that classifies the recorder's modules as unit tests.
    static let recorderClasses = "class unit 1 10\nRecorderAlphaTests unit\nRecorderBetaTests unit\n"

    /// The script's exit status.
    let status: Int32
    /// Its standard output and error together.
    let output: String
    /// The JSON report.
    let report: Report
    /// build/test-work-items.json.
    let workItems: [WorkItem]
    /// build/test-report.md.
    let markdown: String

    /// Writes the streams, the manifest and the listings into a scratch folder and runs the report over them.
    static func judge(
        mode: Mode, streams: [Call], classes: String = recorderClasses, expectedSkips: String? = nil
    ) async throws -> ReportRun {
        let folder = try Tooling.makeScratchDirectory()
        var manifest = ""
        for (index, call) in streams.enumerated() {
            let file = call.file ?? folder.appending(path: "events-\(index).jsonl")
            try call.stream?.write(to: file)
            try call.xunit?.write(to: folder.appending(path: "xunit-\(index)-swift-testing.xml"), atomically: true, encoding: .utf8)
            manifest += "\(call.label)\t\(call.status)\t\(file.path(percentEncoded: false))\t1\t\(folder.appending(path: "xunit-\(index).xml").path(percentEncoded: false))\n"
        }
        let files = ["manifest.tsv": manifest, "classes.txt": classes, "budgets.txt": "unit 180\n"]
        for (name, text) in files {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        let path = { (name: String) in folder.appending(path: name).path(percentEncoded: false) }
        var skips: [String] = []
        if let expectedSkips {
            try expectedSkips.write(to: folder.appending(path: "expected-skips.txt"), atomically: true, encoding: .utf8)
            skips = ["--expected-skips", path("expected-skips.txt")]
        }
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: [
                "-I", Tooling.script("test-report.py").path(percentEncoded: false), "--mode", mode.rawValue,
                "--manifest", path("manifest.tsv"), "--classes", path("classes.txt"),
                "--budgets", path("budgets.txt"), "--json", path("report.json"), "--markdown", path("report.md"),
                "--work-items", path("work-items.json"),
            ] + skips)
        guard result.status != 2 else {
            throw ToolingError.runnerCallsUnexpected("the report refused its inputs: \(result.standardError)")
        }
        return ReportRun(
            status: result.status, output: result.standardOutput + result.standardError,
            report: try JSONDecoder().decode(Report.self, from: Data(contentsOf: folder.appending(path: "report.json"))),
            workItems: try JSONDecoder().decode([WorkItem].self, from: Data(contentsOf: folder.appending(path: "work-items.json"))),
            markdown: try String(contentsOf: folder.appending(path: "report.md"), encoding: .utf8))
    }
}

/// The part of the JSON report the tests read.
struct Report: Decodable {
    /// One test of one stream.
    struct Test: Decodable {
        /// One case of a parameterized test.
        struct Case: Decodable {
            /// The case's display name (its arguments).
            let `case`: String
            /// passed, failed or unfinished.
            let outcome: String
            /// Its longest duration.
            let seconds: Double?
        }

        /// `Module.Suite/name()`.
        let id: String
        /// The class scripts/test-classes.txt gives it, if any row covers it.
        let `class`: String?
        /// passed, failed, skipped, not run (with an allow-list) or unfinished.
        let outcome: String
        /// The allow-list's reason for a test that did not run; nil when the list does not name it.
        let notRunBecause: String?
        /// Its longest duration.
        let seconds: Double?
        /// `own` (cost) or `queue-inclusive` (run).
        let secondsAre: String
        /// Its cases, for a parameterized test whose stream carries case IDs.
        let cases: [Case]
    }

    /// Whether the run passed.
    let passed: Bool
    /// Every reason the run failed.
    let failures: [String]
    /// Every test of every stream.
    let tests: [Test]
}

/// One entry of build/test-work-items.json.
struct WorkItem: Decodable {
    /// slow or unfinished.
    let kind: String
    /// For a slow item: target or ceiling.
    let breach: String?
    /// The test.
    let testID: String
    /// For a slow item: the case or iteration measured (`case 3`), empty for the test's only run.
    let unit: String?
    /// For a slow item: its own duration.
    let observedSeconds: Double?
}

extension RunnerStandIns {
    /// Adds a `<prefix> <class>` row to the throwaway repository's scripts/test-classes.txt.
    func classify(_ prefix: String, as testClass: String) throws {
        let file = repositoryRoot.appending(path: "scripts/test-classes.txt")
        let existing = try String(contentsOf: file, encoding: .utf8)
        try (existing + "\(prefix) \(testClass)\n").write(to: file, atomically: true, encoding: .utf8)
    }
}

extension String {
    /// The word after `option` in a space-separated command line, if any.
    fileprivate func word(after option: String) -> String? {
        let words = split(separator: " ").map(String.init)
        guard let index = words.firstIndex(of: option), index + 1 < words.count else {
            return nil
        }
        return words[index + 1]
    }
}
