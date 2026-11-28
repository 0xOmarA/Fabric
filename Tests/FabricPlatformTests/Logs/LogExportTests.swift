import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import OSLog
import Synchronization
import Testing

/// "Export Logs…" (backbone 7.6, PN 1.14): the export streams the subsystem's entries of both processes to a file,
/// from the unified log for an administrator and by merging the per-process exports otherwise, and no exported line
/// holds a recovery-key-shaped or token-shaped string. The writing, the scan and the merge run on entries the tests
/// hand in, as the store adapter hands them over, and the adapter's query filter and level mapping on values the tests
/// build, so no test here reads the unified log, which persists entries on its own schedule and answers a query in
/// seconds; the opt-in `LogExportStoreChecks` (FabricPlatformChecks) read the real store.
@Suite(.scratchDirectory)
struct LogExportTests {
    /// The entries of two processes, each holding a token and a recovery key, written as the all-processes export and
    /// as one export per process that the merge then joins: every file holds each process's lines with that
    /// process's pid, the merge holds all ten in timestamp order, and no line holds a secret, only its replacement.
    @Test func exportedEntriesOfBothProcessesAreMergedInOrderWithSecretsReplaced() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "export")
        let parent = LogExportSamples.entries(marker: LogExportSamples.parentMarker, pid: 101, firstSecond: 0)
        let child = LogExportSamples.entries(marker: LogExportSamples.childMarker, pid: 202, firstSecond: 1)
        let interleaved = zip(parent, child).flatMap { [$0, $1] }
        let parentFile = folder.appending(path: "parent.log")
        let childFile = folder.appending(path: "child.log")
        let allFile = folder.appending(path: "all.log")
        let mergedFile = folder.appending(path: "merged.log")

        // Act
        let parentSummary = try LogExportFile.write(parent, scope: .thisProcess, to: parentFile)
        let childSummary = try LogExportFile.write(child, scope: .thisProcess, to: childFile)
        let all = try LogExportFile.write(interleaved, scope: .allProcesses, to: allFile)
        let merged = try await LogExportMerge.merge([parentFile, childFile], into: mergedFile)
        let mergedLines = try LogExportSamples.lines(of: mergedFile)
        let allLines = try LogExportSamples.lines(of: allFile)

        // Assert
        #expect(parentSummary == LogExportSummary(scope: .thisProcess, entries: LogExportSamples.linesPerProcess))
        #expect(childSummary == LogExportSummary(scope: .thisProcess, entries: LogExportSamples.linesPerProcess))
        #expect(all == LogExportSummary(scope: .allProcesses, entries: 2 * LogExportSamples.linesPerProcess))
        #expect(merged == 2 * LogExportSamples.linesPerProcess)
        #expect(mergedLines.map(\.message) == allLines.map(\.message))
        #expect(mergedLines.map(\.timestamp) == mergedLines.map(\.timestamp).sorted())
        #expect(mergedLines.map(\.pid) == Array(repeating: ["101", "202"], count: LogExportSamples.linesPerProcess).flatMap { $0 })
        #expect(mergedLines.filter { $0.message.hasPrefix(LogExportSamples.childMarker) }.map(\.pid) == Array(repeating: "202", count: 5))
        #expect(allLines.map(\.fields) == interleaved.map(LogExportSamples.expectedFields))
        for line in mergedLines + allLines {
            #expect(!line.message.contains(LogExportSamples.token))
            #expect(!line.message.contains(LogExportSamples.recoveryKey))
            #expect(line.message.hasSuffix("token <redacted token> key <redacted recovery key>"))
        }
    }

    /// A message with a tab, line breaks and a backslash stays one line: each is written as its escape, and the
    /// level is written by name.
    @Test func exportedMessageStaysOneLineWithItsControlCharactersEscaped() throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "escape").appending(path: "escaped.log")
        let entry = LogExportEntry(
            date: Date(timeIntervalSince1970: 1_791_000_000), processIdentifier: 7, process: "Fab\tric", category: "net\nwork",
            level: .fault, message: "a\tb\nc\r\nd\\e")

        // Act
        let summary = try LogExportFile.write([entry], scope: .thisProcess, to: file)
        let text = try String(contentsOf: file, encoding: .utf8)

        // Assert
        #expect(summary == LogExportSummary(scope: .thisProcess, entries: 1))
        #expect(text == "2026-10-03T04:00:00.000Z\t7\tFab\\tric\tnet\\nwork\tfault\ta\\tb\\nc\\r\\nd\\\\e\n")
    }

    /// Each source is taken, made into its entry and written inside an autorelease pool of its own, which drains
    /// before the next source is taken: the two objects each step autoreleases (one by the sequence, one by the
    /// conversion) are the only ones alive while an entry is made, and none is left once the export returns. Sources
    /// the conversion makes no entry of are skipped and not counted.
    @Test func eachSourceIsTakenAndMadeIntoItsEntryInsideAPoolOfItsOwn() throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "pool").appending(path: "pooled.log")
        let live = LiveObjects()
        let sources = AutoreleasingSources(live: live, count: 6)
        var liveWhileMaking: [Int] = []

        // Act
        let summary = try LogExportFile.write(sources, scope: .thisProcess, to: file) { index in
            live.autoreleaseOne()
            liveWhileMaking.append(live.count)
            return index.isMultiple(of: 3)
                ? nil
                : LogExportEntry(
                    date: LogExportSamples.firstDate, processIdentifier: 7, process: "Fabric", category: "platform", level: .info,
                    message: "entry \(index)")
        }
        let liveAfterExport = live.count
        let lines = try LogExportSamples.lines(of: file)

        // Assert
        #expect(liveWhileMaking == Array(repeating: 2, count: 6))
        #expect(liveAfterExport == 0)
        #expect(summary == LogExportSummary(scope: .thisProcess, entries: 4))
        #expect(lines.map(\.message) == ["entry 5", "entry 4", "entry 2", "entry 1"])
    }

    /// The reach of an export (V1N-14) is the share of its period behind the last entry read: nothing before the first
    /// entry, an entry's place in the period after it, never less than an earlier entry's (a late entry of another
    /// process does not move the bar back), and clamped to the period at both ends.
    @Test func theReachIsTheShareOfThePeriodReadAndNeverGoesBack() {
        // Arrange
        let start = Date(timeIntervalSince1970: 1_000)
        let end = start.addingTimeInterval(200)
        let reach = LogExportReach()
        var shares: [Double?] = [reach.share]

        // Act
        for offset in [50.0, 20.0, 150.0, 400.0] {
            reach.reached(start.addingTimeInterval(offset), from: start, to: end)
            shares.append(reach.share)
        }
        let early = LogExportReach()
        early.reached(start.addingTimeInterval(-30), from: start, to: end)

        // Assert
        #expect(shares == [nil, 0.25, 0.25, 0.75, 1])
        #expect(early.share == 0)
    }

    /// The store query keeps an entry only when its subsystem is the exporter's exactly: not a longer or shorter
    /// subsystem, not one differing in case, not an entry without one, and quotes and format specifiers in the
    /// subsystem are matched as text, not read as predicate syntax.
    @Test func storeQueryKeepsOnlyEntriesOfExactlyTheExportersSubsystem() {
        // Arrange
        let predicate = OSLogExporter(subsystem: "org.fabric.test'it %@").predicate(.thisProcess)
        let candidates: [[String: String]] = [
            ["subsystem": "org.fabric.test'it %@"], ["subsystem": "org.fabric.test'it %@.agent"], ["subsystem": "org.fabric.test'it"],
            ["subsystem": "ORG.FABRIC.TEST'IT %@"], ["subsystem": ""], ["category": "org.fabric.test'it %@"],
        ]

        // Act
        let kept = candidates.map { predicate.evaluate(with: $0) }

        // Assert
        #expect(kept == [true, false, false, false, false, false])
    }

    /// An export of every process keeps the subsystem's entries of the bundle's own processes only: a test build shares
    /// its subsystem with every test executable on the Mac, whose entries outnumbered a test copy's by a thousand to one.
    /// An export of this process keeps every process name, since its store holds no other process.
    @Test func everyProcessQueryKeepsOnlyTheBundlesProcesses() {
        // Arrange
        let exporter = OSLogExporter(subsystem: "org.fabric.test", processes: ["Fabric", "fabric-mcp"])
        let candidates: [[String: String]] = [
            ["subsystem": "org.fabric.test", "process": "Fabric"], ["subsystem": "org.fabric.test", "process": "fabric-mcp"],
            ["subsystem": "org.fabric.test", "process": "swiftpm-testing-helper"], ["subsystem": "org.fabric.test", "process": "fabric"],
            ["subsystem": "org.fabric.other", "process": "Fabric"],
        ]

        // Act
        let every = candidates.map { exporter.predicate(.allProcesses).evaluate(with: $0) }
        let own = candidates.map { exporter.predicate(.thisProcess).evaluate(with: $0) }
        let defaults = OSLogExporter.bundleProcesses

        // Assert
        #expect(every == [true, true, false, false, false])
        #expect(own == [true, true, true, true, false])
        #expect(defaults == [ProcessInfo.processInfo.processName, "fabric-mcp"])
    }

    /// The scan replaces what it replaced before its fast path, over lines holding each shape, shapes next to each other
    /// and near misses: a 31-character run, 14 commas, `Es` with too few characters after it.
    @Test func scannerFastPathKeepsEveryReplacement() {
        // Arrange
        let token = "Ab3" + String(repeating: "x", count: 29)
        let lines = [
            "plain line, nothing here", "token \(token) end", "short Ab3\(String(repeating: "x", count: 28)) end",
            "prefixed syt_abc and mat_Z9 here", "key EsTb 7HrF kgZ7 m8Np 4jLw Fv2c RbXq 9dSm YkPa Zn3T eGhu 5kBn tail",
            "bytes [\((1...16).map(String.init).joined(separator: ", "))]", "fourteen \((1...15).map(String.init).joined(separator: ","))",
            "Es1 only", "two \(token)/syt_q and [\((1...20).map { _ in "7" }.joined(separator: ", "))]",
        ]

        // Act
        let redacted = lines.map(LogExportSecretScanner.redact)

        // Assert
        #expect(redacted[0] == lines[0])
        #expect(redacted[1] == "token <redacted token> end")
        #expect(redacted[2] == lines[2])
        #expect(redacted[3] == "prefixed <redacted token> and <redacted token> here")
        #expect(redacted[4] == "key <redacted recovery key> tail")
        #expect(redacted[5] == "bytes [<redacted bytes>]")
        #expect(redacted[6] == lines[6])
        #expect(redacted[7] == lines[7])
        #expect(redacted[8].contains("<redacted token>") && redacted[8].contains("<redacted bytes>") && !redacted[8].contains("syt_q"))
    }

    /// Every level the unified log names maps to the export's level of that name, and a level this SDK does not name
    /// keeps its raw value, written as `level<raw>`.
    @Test func everyStoreLevelKeepsItsNameAndAnUnnamedOneItsRawValue() throws {
        // Arrange
        let unnamed = try #require(OSLogEntryLog.Level(rawValue: 99))
        let levels: [OSLogEntryLog.Level] = [.undefined, .debug, .info, .notice, .error, .fault, unnamed]

        // Act
        let mapped = levels.map(LogExportLevel.init)

        // Assert
        #expect(mapped == [.undefined, .debug, .info, .notice, .error, .fault, .other(99)])
        #expect(mapped.map(\.name) == ["undefined", "debug", "info", "notice", "error", "fault", "level99"])
    }

    /// The merge keeps each input's order and orders lines by their timestamp field, the first input first on equal
    /// timestamps.
    @Test func mergeOrdersByTimestampAndKeepsInputOrderOnTies() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "merge")
        let first = folder.appending(path: "first.log")
        let second = folder.appending(path: "second.log")
        try "2026-10-07T10:00:00.000Z\t1\ta\n2026-10-07T10:00:02.000Z\t1\tc\n2026-10-07T10:00:03.000Z\t1\te".write(
            to: first, atomically: true, encoding: .utf8)
        try "2026-10-07T10:00:01.000Z\t2\tb\n2026-10-07T10:00:02.000Z\t2\td\n".write(to: second, atomically: true, encoding: .utf8)
        let destination = folder.appending(path: "merged.log")

        // Act
        let count = try await LogExportMerge.merge([first, second], into: destination)
        let merged = try String(contentsOf: destination, encoding: .utf8)

        // Assert
        #expect(count == 5)
        #expect(
            merged
                == "2026-10-07T10:00:00.000Z\t1\ta\n2026-10-07T10:00:01.000Z\t2\tb\n2026-10-07T10:00:02.000Z\t1\tc\n"
                + "2026-10-07T10:00:02.000Z\t2\td\n2026-10-07T10:00:03.000Z\t1\te\n")
    }

    /// The scanner replaces recovery keys written together or grouped, prefixed tokens (also ones too short or of too few
    /// kinds of character to be taken for a long mixed run), long mixed runs and printed byte arrays of 16 or more
    /// numbers (a store ID or key check reflected by `String(describing:)`), and keeps Fabric's own identifiers:
    /// lower-case hex keys, hash-masked values, ordinary words and short lists of numbers.
    @Test func scannerReplacesSecretShapesAndKeepsFabricIdentifiers() {
        // Arrange
        let grouped = stride(from: 0, to: 48, by: 4).map { LogExportSamples.recoveryKey.dropFirst($0).prefix(4) }.joined(separator: " ")
        let texts = [
            "key " + LogExportSamples.recoveryKey, "key " + grouped, "header syt_YWxpY2U_aBcDeFgHiJkLmNoPqRsT_0a1B2c", "bare " + LogExportSamples.token,
            "account 00112233445566778899aabbccddeeff build ffeeddccbbaa99887766554433221100", "masked <mask.hash: 'Zm9vYmFyYmF6cXV4MTIzNA=='>",
            "format_string and summary_count stay", "short syt_YWxpY2U_c2hvcnQ", "plain mat_" + String(repeating: "abcdefghij", count: 4),
            "check usable(storeID: [" + (0..<16).map { String($0 * 16) }.joined(separator: ", ") + "])",
            "counts 1, 2, 3 and versions [0, 0, 0, 0, 0, 0, 0, 7]",
        ]

        // Act
        let redacted = texts.map(LogExportSecretScanner.redact)

        // Assert
        #expect(
            redacted == [
                "key <redacted recovery key>", "key <redacted recovery key>", "header <redacted token>", "bare <redacted token>",
                "account 00112233445566778899aabbccddeeff build ffeeddccbbaa99887766554433221100", "masked <mask.hash: 'Zm9vYmFyYmF6cXV4MTIzNA=='>",
                "format_string and summary_count stay", "short <redacted token>", "plain <redacted token>",
                "check usable(storeID: [<redacted bytes>])", "counts 1, 2, 3 and versions [0, 0, 0, 0, 0, 0, 0, 7]",
            ])
    }
}

/// The values the log export tests log and look for.
enum LogExportSamples {
    /// Lines each process logs.
    static let linesPerProcess = 5
    /// The parent's marker.
    static let parentMarker = "parent-marker"
    /// The child's marker.
    static let childMarker = "child-marker"
    /// A token of tuwunel's shape (32 mixed-case alphanumerics).
    static let token = "Qx7pLm2ZrT9vWc4KsN8bHd3FgJ6yAe5U"
    /// A recovery key of the spec's shape.
    static let recoveryKey = "EsTcLW2KPGiFwKEA3As5g5c4BXwkqeeJZJV8Q9fugUMNUE4d"
    /// The secret part of every logged line.
    static let secrets = "token \(token) key \(recoveryKey)"
    /// The instant the sample entries start at: 2026-10-03T04:00:00Z.
    static let firstDate = Date(timeIntervalSince1970: 1_791_000_000)

    /// The entries one process logs: `linesPerProcess` notice lines with `marker`, their index and the secrets, two
    /// seconds apart from `firstSecond` seconds after `firstDate`.
    static func entries(marker: String, pid: Int32, firstSecond: Int) -> [LogExportEntry] {
        (0..<linesPerProcess).map { index in
            LogExportEntry(
                date: firstDate.addingTimeInterval(Double(firstSecond + 2 * index)), processIdentifier: pid, process: "Fabric",
                category: "platform", level: .notice, message: "\(marker) \(index) \(secrets)")
        }
    }

    /// The fields an export line of `entry` holds: its timestamp, pid, process, category, level and scanned message.
    static func expectedFields(_ entry: LogExportEntry) -> [String] {
        [
            entry.date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), String(entry.processIdentifier), entry.process,
            entry.category, "notice", entry.message.replacing(secrets, with: "token <redacted token> key <redacted recovery key>"),
        ]
    }

    /// The lines of an export file.
    static func lines(of file: URL) throws -> [ExportedLine] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { ExportedLine(String($0)) }
    }
}

/// One exported line split into its fields.
struct ExportedLine {
    /// Every tab-separated field.
    let fields: [String]
    /// The timestamp.
    let timestamp: String
    /// The pid.
    let pid: String
    /// The message.
    let message: String

    /// The fields of `line`.
    init(_ line: String) {
        let fields = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        self.fields = fields
        timestamp = fields.first ?? ""
        pid = fields.count > 1 ? fields[1] : ""
        message = fields.count > 5 ? fields[5] : ""
    }
}

/// Counts the `TrackedObject`s alive, so a test can tell how long an autorelease pool kept them.
final class LiveObjects: NSObject, Sendable {
    /// The objects alive now.
    private let live = Mutex(0)

    /// The number of objects alive.
    var count: Int {
        live.withLock { $0 }
    }

    /// A new counted object, for `autoreleaseOne()` to read through key-value coding.
    @objc var fresh: TrackedObject {
        TrackedObject(counting: self)
    }

    /// Makes one object and leaves it to the innermost autorelease pool, which then holds the only reference to it:
    /// read through key-value coding, an Objective-C getter's result is handed out autoreleased, as an
    /// `OSLogEntryLog`'s properties are.
    func autoreleaseOne() {
        _ = value(forKey: "fresh")
    }

    /// Adds `delta` to the count.
    fileprivate func change(by delta: Int) {
        live.withLock { $0 += delta }
    }
}

/// An Objective-C object that counts itself in `LiveObjects` from its creation to its deallocation.
final class TrackedObject: NSObject {
    /// The count it is part of.
    private let counted: LiveObjects

    /// A new object, counted.
    init(counting live: LiveObjects) {
        counted = live
        super.init()
        live.change(by: 1)
    }

    /// Takes the object out of the count once its last reference is gone.
    deinit {
        counted.change(by: -1)
    }
}

/// `count` sources, the indices `count - 1` down to 0, each of whose `next()` autoreleases one object, as a store's
/// enumerator hands out autoreleased entries.
struct AutoreleasingSources: Sequence, IteratorProtocol {
    /// Where the autoreleased objects are counted.
    let live: LiveObjects
    /// The sources not yet taken.
    private var remaining: Int

    /// Sources counting their objects in `live`.
    init(live: LiveObjects, count: Int) {
        self.live = live
        remaining = count
    }

    /// The next index, after autoreleasing one object; `nil` once all are taken.
    mutating func next() -> Int? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        live.autoreleaseOne()
        return remaining
    }
}
