package import Foundation

/// A test's read of a store by the system's `sqlite3` (a counterpart that shares no code with Fabric), opened read-only
/// beside a running app or agent: the one way the test targets call the tool with `-readonly`, so no reader forgets to
/// wait for a lock (FabricToolingTests' `StoreToolReadGuardTests` refuses any other).
///
/// The stores run in WAL mode, where a writer never blocks a reader, but a reader can still meet a lock the app takes
/// for its own reasons: the compaction job's `wal_checkpoint(TRUNCATE)`, the last connection's checkpoint and removal of
/// the log when a store closes, the log's recovery after a crash. Without a wait the tool gives up at once ("database is
/// locked (5)": `BundledAgentTests/agentRunsDataJobInChunksToItsEnd`, 2026-11-16 17:00). So the tool waits for a lock up
/// to `lockWait`; a read that took longer than `reportedWait` says so on standard error, with how long, since a lock
/// that long is the app's to explain; and a read the tool could not make fails with the tool's own words, never as no
/// rows.
///
/// ```swift
/// let total = try StoreToolRead.values(of: "SELECT total FROM migration_job", in: storePath)
/// ```
package enum StoreToolRead {
    /// The longest the tool waits for a lock (`.timeout`).
    package static let lockWait = Duration.seconds(5)
    /// A read that took longer than this is reported with its time.
    package static let reportedWait = Duration.seconds(1)
    /// The tool.
    private static let tool = URL(filePath: "/usr/bin/sqlite3")

    /// The arguments of a read of `query` in the store at `path`: read-only, waiting up to `lockWait` for a lock.
    package static func arguments(of query: String, in path: String) -> [String] {
        ["-readonly", "-cmd", ".timeout \(lockWait.components.seconds * 1_000)", path, query.hasSuffix(";") ? query : query + ";"]
    }

    /// The tool's output of `query` in the store at `path`, one line per row.
    package static func output(of query: String, in path: String) throws(HarnessFailure) -> String {
        let probe = Process()
        probe.executableURL = tool
        probe.arguments = arguments(of: query, in: path)
        let output = Pipe()
        let error = Pipe()
        probe.standardOutput = output
        probe.standardError = error
        probe.standardInput = FileHandle.nullDevice
        let started = ContinuousClock.now
        do {
            try probe.run()
        } catch {
            throw .launchFailed(name: "sqlite3", reason: "\(error)")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        probe.waitUntilExit()
        let took = started.duration(to: .now)
        let file = URL(filePath: path).lastPathComponent
        if took > reportedWait {
            FileHandle.standardError.write(
                Data("store read: sqlite3 took \(String(format: "%.1f", Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18)) s on \(file) for \"\(query)\": a lock held that long is the app's\n".utf8))
        }
        guard probe.terminationStatus == 0 else {
            throw .storeReadFailed(query: query, file: file, status: probe.terminationStatus, reason: errorText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The single-column rows `query` selects in the store at `path`, as text.
    package static func values(of query: String, in path: String) throws(HarnessFailure) -> [String] {
        try output(of: query, in: path).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The one integer `query` selects in the store at `path`.
    package static func integer(_ query: String, in path: String) throws(HarnessFailure) -> Int64 {
        let text = try output(of: query, in: path).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int64(text) else {
            throw .malformed(what: "the integer of \"\(query)\" in \(URL(filePath: path).lastPathComponent)", reason: "sqlite3 printed \"\(text.prefix(200))\"")
        }
        return value
    }
}
