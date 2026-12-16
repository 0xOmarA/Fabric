import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh` hands every `swift test` call an event stream and an xUnit report, and its exit status and
/// reports follow scripts/test-report.py's judgement of them (the stand-in `swift` writes the streams).
@Suite(.scratchDirectory)
struct RunnerEventStreamTests {
    /// Each `swift test` call of a run (the locale suite makes three) gets a stream and an xUnit report of its own in
    /// the run folder, and the run writes its own reports even when an enclosing run has a report destination.
    @Test func everySwiftTestCallGetsItsOwnStreamAndXUnitReport() async throws {
        let repository = try await RunnerStandIns()
        let enclosing = try Tooling.makeScratchDirectory()
        let enclosingReport = enclosing.appending(path: "test-report.md")
        let enclosingContents = "Enclosing run report\n"
        try enclosingContents.write(to: enclosingReport, atomically: true, encoding: .utf8)
        var inherited = ProcessInfo.processInfo.environment
        inherited["FABRIC_TEST_REPORT_DIR"] = enclosing.path(percentEncoded: false)

        let result = try await Tooling.run(repository.runner, arguments: ["locale"], environment: repository.environment, inheriting: inherited)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let streams = calls.compactMap { $0.word(after: "--event-stream-output-path") }
        let reports = calls.compactMap { $0.word(after: "--xunit-output") }

        #expect(result.status == 0, "\(result.standardError)")
        #expect(calls.count == 3)
        #expect(Set(streams).count == 3 && streams.allSatisfy { $0.hasSuffix(".jsonl") })
        #expect(Set(reports).count == 3 && reports.allSatisfy { $0.hasSuffix(".xml") })
        #expect(FileManager.default.fileExists(atPath: repository.repositoryRoot.appending(path: "build/test-report.md").path()))
        #expect(try String(contentsOf: enclosingReport, encoding: .utf8) == enclosingContents)
    }

    /// Every `swift test` call, of an ordinary run and of a cost run alike, gets
    /// `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1`: without it a real stream carries no case IDs, so cases that
    /// run in parallel could not be paired and `cost` could not measure each case.
    @Test(arguments: [["locale"], ["cost", "unit"]])
    func everySwiftTestCallEnablesTheCaseFieldsOfTheStream(arguments: [String]) async throws {
        let repository = try await RunnerStandIns()

        let result = try await Tooling.run(repository.runner, arguments: arguments, environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let fields = try repository.lines(of: repository.eventFieldsLog)

        #expect(result.status == 0, "\(result.standardError)")
        #expect(!calls.isEmpty)
        #expect(fields == Array(repeating: "1", count: calls.count))
    }

    /// `cost` without a suite measures every suite of `all` but lint, each serially and labelled as a cost call.
    @Test func costWithoutASuiteMeasuresEverySuiteOfAll() async throws {
        let repository = try await RunnerStandIns()

        let result = try await Tooling.run(repository.runner, arguments: ["cost"], environment: repository.environment)
        let calls = try repository.lines(of: repository.swiftLog).filter { $0.hasPrefix("test ") }
        let streams = calls.compactMap { $0.word(after: "--event-stream-output-path") }.map { URL(filePath: $0).lastPathComponent }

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
        let repository = try await RunnerStandIns()
        let events = try stream.events(in: repository.scratch)

        let result = try await Tooling.run(
            repository.runner, arguments: ["unit"], environment: repository.environment.merging(["FAKE_SWIFT_EVENTS": events]) { _, new in new })

        #expect(result.status == 1)
        #expect(result.standardError.contains("test-report: \(stream.reason)"))
    }
}

/// A stream the stand-in `swift test` writes for a run that must fail, and the report line that names why.
enum StreamCase: String, CaseIterable, Sendable, RawValueTestArgument {
    /// The recorded failure in the Alpha bundle.
    case failedTest
    /// No stream at all, as SwiftPM leaves after a crash.
    case noStream
    /// A stream with nothing in it.
    case emptyStream

    /// The start of the runner's report line that names the failure.
    var reason: String {
        switch self {
        case .failedTest: "FAILED RecorderAlphaTests.OutcomeTests/fails() (unit)"
        case .noStream: "unit: no event stream: swift test exited 0 without writing"
        case .emptyStream: "unit: the event stream holds no run although swift test exited 0"
        }
    }

    /// The `FAKE_SWIFT_EVENTS` value: a stream file written into `folder`, or `none`.
    func events(in folder: URL) throws -> String {
        let file = folder.appending(path: "\(rawValue).jsonl")
        switch self {
        case .failedTest:
            try EventStream.recorded("recorded-parallel").onlyBundle(of: "RecorderAlphaTests").write(to: file)
        case .noStream:
            return "none"
        case .emptyStream:
            try EventStream(lines: []).write(to: file)
        }
        return file.path(percentEncoded: false)
    }
}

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

    /// Writes the stream to `url`.
    func write(to url: URL) throws {
        try lines.map { $0 + "\n" }.joined().write(to: url, atomically: true, encoding: .utf8)
    }

    private static func object(_ line: String) throws -> (payloadKind: String?, testID: String?) {
        let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        let payload = json?["payload"] as? [String: Any]
        return (payload?["kind"] as? String, (payload?["testID"] ?? payload?["id"]) as? String)
    }
}

struct RunReport: Decodable {
    struct Call: Decodable {
        let label: String
        let seconds: Double
        let hang: Stop?
    }

    struct Stop: Decodable {
        struct Wait: Decodable {
            let awaits: String
        }
        let stoppedWith: String
        let intervalSeconds: Int
        let unattributedWaits: [Wait]
    }

    struct Test: Decodable {
        let id: String
        let outcome: String
        let suite: String
        let pendingWaits: [String]?
    }

    struct Total: Decodable {
        let name: String
        let seconds: Double
    }

    let streams: [Call]
    let tests: [Test]
    let totals: [Total]
    let failures: [String]

    var hang: Stop? { streams.first?.hang }
    var unfinished: [Test] { tests.filter { $0.outcome == "unfinished" } }

    func outcome(_ label: String, _ test: String) -> String? {
        tests.first { $0.suite == label && $0.id == test }?.outcome
    }

    static func latest(in repository: RunnerStandIns) throws -> RunReport {
        let runs = try FileManager.default.contentsOfDirectory(at: repository.runRoot, includingPropertiesForKeys: nil)
        guard runs.count == 1, let run = runs.first else {
            throw ToolingError.runnerCallsUnexpected("expected one run folder, found \(runs.count)")
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: run.appending(path: "test-report.json")))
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
