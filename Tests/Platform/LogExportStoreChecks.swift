import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import OSLog
import Testing

/// "Export Logs…" (PN 1.14) against the real unified log: the store adapter `OSLogExporter` opens the store of each
/// scope, asks it for the subsystem's entries from the export's start, keeps the log entries and maps their levels.
/// The unit tests (`LogExportTests`) cover the writing, the scan, the merge, the query's filter and the level mapping
/// on values they build; only a real store shows that the adapter hands those to the store and reads its answer.
/// These checks read the unified log, which answers in seconds, so they run only with the opt-in platform suite.
///
/// Weaker oracle for the administrator's store: entries of other processes reach it only once `logd` has persisted
/// them, on its own schedule, so the all-processes check observes which store the export chose, never the agent's
/// lines in it.
@Suite(.scratchDirectory) struct LogExportStoreChecks {
    /// This process's export since a start holds exactly the subsystem's log lines logged after it, with this
    /// process's pid, their category and their levels by name: not a line of a longer subsystem, not a signpost of
    /// the subsystem, and nothing at all for a start after them (this store hands out every entry of the process
    /// wherever the read starts, so the export leaves out the earlier ones itself). The starts are the distant past and
    /// future, so no check reads the clock.
    @Test func thisProcessExportHoldsOnlyTheSubsystemsLogLinesSinceItsStart() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "store")
        let subsystem = LogExportStoreChecks.uniqueSubsystem()
        let start = Date.distantPast
        let logger = Logger(subsystem: subsystem, category: "check")
        logger.notice("store check notice")
        Logger(subsystem: subsystem + ".other", category: "check").notice("store check other subsystem")
        OSSignposter(subsystem: subsystem, category: "check").emitEvent("store check signpost")
        logger.error("store check error")
        logger.fault("store check fault")
        let exporter = OSLogExporter(subsystem: subsystem)
        let file = folder.appending(path: "this.log")

        // Act
        let summary = try await exporter.export(.thisProcess, since: start, to: file)
        let later = try await exporter.export(.thisProcess, since: .distantFuture, to: folder.appending(path: "later.log"))
        let lines = try LogExportStoreChecks.fields(of: file)

        // Assert
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        #expect(summary == LogExportSummary(scope: .thisProcess, entries: 3))
        #expect(later == LogExportSummary(scope: .thisProcess, entries: 0))
        #expect(
            lines.map { [$0[1], $0[3], $0[4], $0[5]] } == [
                [pid, "check", "notice", "store check notice"], [pid, "check", "error", "store check error"],
                [pid, "check", "fault", "store check fault"],
            ])
    }

    /// The export `exportRecent` makes reads every process's store exactly when this user may open it (an
    /// administrator), and falls back to this process's own store otherwise; from the distant future it holds nothing
    /// either way. The start keeps the read short: the last 24 hours of every process take many seconds.
    @Test func everyProcessIsReadExactlyWhenTheLocalStoreOpens() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "recent").appending(path: "recent.log")
        let subsystem = LogExportStoreChecks.uniqueSubsystem()
        Logger(subsystem: subsystem, category: "check").notice("store check before the start")
        let exporter = OSLogExporter(subsystem: subsystem)
        let localStore = Result { try OSLogStore.local() }

        // Act
        let summary = try await exporter.exportEveryProcessIfAllowed(since: .distantFuture, to: file)

        // Assert
        switch localStore {
        case .success: #expect(summary == LogExportSummary(scope: .allProcesses, entries: 0))
        case .failure: #expect(summary == LogExportSummary(scope: .thisProcess, entries: 0))
        }
    }

    /// A subsystem no other run logs to, so a check reads only its own lines.
    private static func uniqueSubsystem() -> String {
        "org.fabric.checks.log-export.\(UUID().uuidString)"
    }

    /// The tab-separated fields of each line of an export file (six per line).
    private static func fields(of file: URL) throws -> [[String]] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { line in
            line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
        }
    }
}
