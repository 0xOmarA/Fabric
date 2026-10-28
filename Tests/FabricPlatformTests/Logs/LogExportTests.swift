import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing
import os

/// "Export Logs…" (backbone 7.6, PN 1.14): the export streams the subsystem's entries of both processes to a file,
/// from the unified log for an administrator and by merging the per-process exports otherwise, and no exported line
/// holds a recovery-key-shaped or token-shaped string. Each test logs under a subsystem of its own, so no other
/// process's entries are counted.
@Suite(.scratchDirectory)
struct LogExportTests {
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
    /// The child's per-process export.
    static let childFile = "child.log"
    /// Written by the child, holding its pid, once its export is written.
    static let childDoneMarker = "child-done"
    /// A token of tuwunel's shape (32 mixed-case alphanumerics).
    static let token = "Qx7pLm2ZrT9vWc4KsN8bHd3FgJ6yAe5U"
    /// A recovery key of the spec's shape.
    static let recoveryKey = "EsTcLW2KPGiFwKEA3As5g5c4BXwkqeeJZJV8Q9fugUMNUE4d"
    /// The secret part of every logged line.
    static let secrets = "token \(token) key \(recoveryKey)"

    /// Exports every process's entries until both processes' markers are in the file (the unified log persists
    /// entries asynchronously), or the deadline passes, returning the last export's summary.
    static func exportUntilComplete(_ exporter: OSLogExporter, since start: Date, to file: URL) async throws -> LogExportSummary {
        let deadline = ContinuousClock.now + .seconds(60)
        while true {
            let summary = try await exporter.export(.allProcesses, since: start, to: file)
            let markers = try lines(of: file).map(\.message)
            let complete =
                markers.filter { $0.hasPrefix(parentMarker) }.count == linesPerProcess && markers.filter { $0.hasPrefix(childMarker) }.count == linesPerProcess
            if complete || ContinuousClock.now >= deadline {
                return summary
            }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The lines of an export file.
    static func lines(of file: URL) throws -> [ExportedLine] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { ExportedLine(String($0)) }
    }
}

/// One exported line split into its fields.
struct ExportedLine {
    /// The timestamp.
    let timestamp: String
    /// The pid.
    let pid: String
    /// The message.
    let message: String

    /// The fields of `line`.
    init(_ line: String) {
        let fields = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        timestamp = fields.first ?? ""
        pid = fields.count > 1 ? fields[1] : ""
        message = fields.count > 5 ? fields[5] : ""
    }
}
