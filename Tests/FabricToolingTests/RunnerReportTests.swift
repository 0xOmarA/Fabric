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
    @Test func sameNamesInOtherSuitesAndModulesStaySeparateTests() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").recordingFailure(of: "RecorderBetaTests.SharedNameTests/same()")

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])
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
    @Test func parameterizedCasesArePairedByCaseIDAndTheFailingCaseFailsTheTest() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel")

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 1, stream: stream)])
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
    func outcomesOfTheRecordedRunFollowTheirEvents(fixture: String) throws {
        // Arrange
        let stream = try EventStream.recorded(fixture)

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 1, stream: stream)])
        let outcomes = Dictionary(uniqueKeysWithValues: judged.report.tests.map { ($0.id, $0.outcome) })

        // Assert
        #expect(outcomes == [
            "RecorderAlphaTests.OutcomeTests/cases(value:)": "failed", "RecorderAlphaTests.OutcomeTests/fails()": "failed",
            "RecorderAlphaTests.OutcomeTests/skipped()": "skipped", "RecorderAlphaTests.OutcomeTests/knownIssue()": "passed",
            "RecorderAlphaTests.OutcomeTests/crashes()": "passed", "RecorderAlphaTests.OtherSuiteTests/same()": "passed",
            "RecorderAlphaTests.SharedNameTests/same()": "passed", "RecorderBetaTests.SharedNameTests/same()": "passed",
        ])
    }

    /// A process that dies inside a test (here inside `crashes()`, as the recorder's crash run does) leaves a stream
    /// whose started tests never end: they are unfinished work items and the run fails, while the bundle that ended
    /// before keeps its outcomes.
    @Test func crashMidRunLeavesItsStartedTestsUnfinishedAndFailsTheRun() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel")
            .cutAfter(kind: "testStarted", of: "RecorderAlphaTests.OutcomeTests/crashes()")

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 134, stream: stream)])
        let outcomes = Dictionary(uniqueKeysWithValues: judged.report.tests.map { ($0.id, $0.outcome) })

        // Assert
        #expect(judged.status == 1)
        #expect(outcomes["RecorderAlphaTests.OutcomeTests/crashes()"] == "unfinished")
        #expect(outcomes["RecorderBetaTests.SharedNameTests/same()"] == "passed")
        #expect(judged.report.failures.contains("unit: 1 of 2 test runs started and never ended (fewer ended than started events)"))
        #expect(judged.workItems.contains { $0.kind == "unfinished" && $0.testID == "RecorderAlphaTests.OutcomeTests/crashes()" })
    }

    /// SwiftPM writes no stream at all when a test process crashes (the recorder's crash run shows it), so a call
    /// without a stream fails the run, whatever its exit status.
    @Test(arguments: [Int32(0), Int32(1)])
    func callWithoutAStreamFailsTheRun(status: Int32) throws {
        // Arrange
        let missing = try Tooling.makeScratchDirectory().appending(path: "never-written.jsonl")

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: status, file: missing)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures.contains { $0.hasPrefix("unit: no event stream: swift test exited \(status) without writing") })
    }

    /// An empty stream from a call that exited 0 is a hollow pass: nothing vouches for its tests, so it fails.
    @Test func emptyStreamWithExitZeroFails() throws {
        // Arrange
        let stream = EventStream(lines: [])

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures == [
            "unit: the event stream holds no run although swift test exited 0: nothing vouches for its tests"
        ])
    }

    /// A filtered call that matched no test still writes its runs (one per bundle), each ended: it passes, so the
    /// empty-stream rule never fails a narrow `--filter` run.
    @Test func streamOfACallThatMatchedNothingPasses() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-no-match")

        // Act
        let judged = try ReportRun.judge(mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)])

        // Assert
        #expect(judged.status == 0, "\(judged.report.failures)")
        #expect(judged.report.tests.isEmpty)
    }

    /// In a parallel run a test's duration includes the time it waited for the others, so a test that took two
    /// minutes there is reported as queue-inclusive and fails nothing.
    @Test func slowTestInAParallelStreamDoesNotFail() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 120)

        // Act
        let judged = try ReportRun.judge(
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
    /// fails and lists a slow work item; nothing calls the test flaky and the verdict file stays as it was.
    @Test func slowTestInACostStreamFailsAndBecomesASlowWorkItemWithoutAVerdict() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 120)
        let verdicts = "# no deleted tests\n"

        // Act
        let judged = try ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)], verdicts: verdicts,
            classes: ReportRun.recorderClasses)

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures.contains { $0.hasPrefix("CEILING RecorderBetaTests.SharedNameTests/same() (cost-unit): 120.") })
        #expect(judged.workItems.map(\.kind) == ["slow"])
        #expect(judged.workItems.first?.breach == "ceiling")
        #expect((judged.workItems.first?.observedSeconds ?? 0) >= 120)
        #expect(!judged.output.contains("FLAKY") && !judged.markdown.contains("FLAKY"))
        #expect(judged.verdictsAfter == verdicts)
    }

    /// A cost run's test over its class target but under its ceiling is a slow work item and fails nothing.
    @Test func costTestOverTargetUnderCeilingIsASlowWorkItemOnly() throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 4)

        // Act
        let judged = try ReportRun.judge(
            mode: .cost, streams: [.init(label: "cost-unit", status: 0, stream: stream)], classes: ReportRun.recorderClasses)

        // Assert
        #expect(judged.status == 0, "\(judged.report.failures)")
        #expect(judged.workItems.map(\.kind) == ["slow"])
        #expect(judged.workItems.first?.breach == "target")
    }

    /// A deleted test that a run still discovers fails it, whether its replacement is pending or has landed.
    @Test(arguments: ["pending E-REPORT", "replaced-by RecorderBetaTests.SharedNameTests/sameAgain"])
    func discoveredTestListedInTheVerdictsFailsTheRun(state: String) throws {
        // Arrange
        let stream = try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
        let verdicts = "RecorderBetaTests.SharedNameTests/same | wall-clock-wait | e15803ce | \(state)\n"

        // Act
        let judged = try ReportRun.judge(
            mode: .run, streams: [.init(label: "unit", status: 0, stream: stream)], verdicts: verdicts)

        // Assert
        #expect(judged.status == 1)
        #expect(judged.report.failures.count == 1)
        #expect(judged.report.failures.first?.hasPrefix("DELETED RecorderBetaTests.SharedNameTests/same() (unit) is listed") == true)
        #expect(judged.workItems.isEmpty)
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
    /// the run folder, and the run writes build/test-report.md and build/test-work-items.json.
    @Test func everySwiftTestCallGetsItsOwnStreamAndXUnitReport() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["locale"], environment: repository.environment)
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
    }

    /// A stream holding a failed test fails the run even when `swift test` exited 0, and a call that wrote no
    /// stream fails it too: the console and the exit status alone never pass a run.
    @Test(arguments: [StreamCase.failedTest, .noStream, .emptyStream])
    func runFailsOnTheStreamEvenWhenSwiftExitedZero(stream: StreamCase) throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let events = try stream.events(in: repository.scratch)

        // Act
        let result = try Tooling.run(
            repository.runner, arguments: ["unit"], environment: repository.environment.merging(["FAKE_SWIFT_EVENTS": events]) { _, new in new })

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test-report: \(stream.reason)"))
    }

    /// `cost` runs the suite serially and fails on a test over its ceiling, writing the slow work item; the same
    /// stream from an ordinary `unit` run, which runs in parallel, passes.
    @Test func costRunsSeriallyAndFailsOnACeilingThatAParallelRunIgnores() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try repository.classify("RecorderBetaTests", as: "unit")
        let slow = repository.scratch.appending(path: "slow.jsonl")
        try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests")
            .delayingEnd(of: "RecorderBetaTests.SharedNameTests/same()", bySeconds: 120).write(to: slow)
        let environment = repository.environment.merging(["FAKE_SWIFT_EVENTS": slow.path(percentEncoded: false)]) { _, new in new }

        // Act
        let parallel = try Tooling.run(repository.runner, arguments: ["unit"], environment: environment)
        let parallelCalls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let cost = try Tooling.run(repository.runner, arguments: ["cost", "unit"], environment: environment)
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

    /// A run that discovers a test the verdict file lists as deleted fails, naming it.
    @Test func runDiscoveringATestListedInTheVerdictsFails() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try repository.listInVerdicts("RecorderBetaTests.SharedNameTests/same")
        let stream = repository.scratch.appending(path: "beta.jsonl")
        try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderBetaTests").write(to: stream)

        // Act
        let result = try Tooling.run(
            repository.runner, arguments: ["unit"],
            environment: repository.environment.merging(["FAKE_SWIFT_EVENTS": stream.path(percentEncoded: false)]) { _, new in new })

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test-report: DELETED RecorderBetaTests.SharedNameTests/same() (unit) is listed"))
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

        /// A call whose stream is written before the report runs.
        init(label: String, status: Int32, stream: EventStream) {
            self.label = label
            self.status = status
            self.file = nil
            self.stream = stream
        }

        /// A call whose manifest names `file`, which may not exist.
        init(label: String, status: Int32, file: URL) {
            self.label = label
            self.status = status
            self.file = file
            self.stream = nil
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
    /// The verdict file after the run.
    let verdictsAfter: String

    /// Writes the streams, the manifest and the listings into a scratch folder and runs the report over them.
    static func judge(
        mode: Mode, streams: [Call], verdicts: String = "# no deleted tests\n", classes: String = recorderClasses
    ) throws -> ReportRun {
        let folder = try Tooling.makeScratchDirectory()
        var manifest = ""
        for (index, call) in streams.enumerated() {
            let file = call.file ?? folder.appending(path: "events-\(index).jsonl")
            try call.stream?.write(to: file)
            manifest += "\(call.label)\t\(call.status)\t\(file.path(percentEncoded: false))\t1\t\(folder.appending(path: "xunit-\(index).xml").path(percentEncoded: false))\n"
        }
        let files = ["manifest.tsv": manifest, "verdicts.txt": verdicts, "classes.txt": classes, "budgets.txt": "unit 180\n"]
        for (name, text) in files {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
        let path = { (name: String) in folder.appending(path: name).path(percentEncoded: false) }
        let result = try Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: [
                "-I", Tooling.script("test-report.py").path(percentEncoded: false), "--mode", mode.rawValue,
                "--manifest", path("manifest.tsv"), "--verdicts", path("verdicts.txt"), "--classes", path("classes.txt"),
                "--budgets", path("budgets.txt"), "--json", path("report.json"), "--markdown", path("report.md"),
                "--work-items", path("work-items.json"),
            ])
        guard result.status != 2 else {
            throw ToolingError.runnerCallsUnexpected("the report refused its inputs: \(result.standardError)")
        }
        return ReportRun(
            status: result.status, output: result.standardOutput + result.standardError,
            report: try JSONDecoder().decode(Report.self, from: Data(contentsOf: folder.appending(path: "report.json"))),
            workItems: try JSONDecoder().decode([WorkItem].self, from: Data(contentsOf: folder.appending(path: "work-items.json"))),
            markdown: try String(contentsOf: folder.appending(path: "report.md"), encoding: .utf8),
            verdictsAfter: try String(contentsOf: folder.appending(path: "verdicts.txt"), encoding: .utf8))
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
        /// passed, failed, skipped or unfinished.
        let outcome: String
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
