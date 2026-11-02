import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// "Export Logs…" (backbone 7.6, PN 1.14): the export streams the subsystem's entries of both processes to a file,
/// from the unified log for an administrator and by merging the per-process exports otherwise, and no exported line
/// holds a recovery-key-shaped or token-shaped string. The writing, the scan and the merge run on entries the tests
/// hand in, as the store adapter hands them over, so no test reads the unified log, which persists entries on its own
/// schedule and answers a query in seconds.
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

    /// The scanner replaces recovery keys written together or grouped, prefixed tokens and long mixed runs, and keeps
    /// Fabric's own identifiers: lower-case hex keys, hash-masked values and ordinary words.
    @Test func scannerReplacesSecretShapesAndKeepsFabricIdentifiers() {
        // Arrange
        let grouped = stride(from: 0, to: 48, by: 4).map { LogExportSamples.recoveryKey.dropFirst($0).prefix(4) }.joined(separator: " ")
        let texts = [
            "key " + LogExportSamples.recoveryKey, "key " + grouped, "header syt_YWxpY2U_aBcDeFgHiJkLmNoPqRsT_0a1B2c", "bare " + LogExportSamples.token,
            "account 00112233445566778899aabbccddeeff build ffeeddccbbaa99887766554433221100", "masked <mask.hash: 'Zm9vYmFyYmF6cXV4MTIzNA=='>",
            "format_string and summary_count stay",
        ]

        // Act
        let redacted = texts.map(LogExportSecretScanner.redact)

        // Assert
        #expect(
            redacted == [
                "key <redacted recovery key>", "key <redacted recovery key>", "header <redacted token>", "bare <redacted token>",
                "account 00112233445566778899aabbccddeeff build ffeeddccbbaa99887766554433221100", "masked <mask.hash: 'Zm9vYmFyYmF6cXV4MTIzNA=='>",
                "format_string and summary_count stay",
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
