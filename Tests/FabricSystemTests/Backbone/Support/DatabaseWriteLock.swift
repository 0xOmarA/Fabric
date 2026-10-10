import FabricTestHarness
import Foundation

/// The write lock of one SQLite database held by a separate `sqlite3` process (`BEGIN IMMEDIATE`), so a host's writes
/// to that file fail with `busy` after their timeout while its reads go on (BB-A25: the inbox delete after an import
/// fails). The process is the system's `sqlite3`, a counterpart that shares no code with Fabric; it exits at `release()`
/// or when the test process closes its standard input.
final class DatabaseWriteLock: Sendable {
    /// The `sqlite3` process.
    private let process: ManagedProcess

    /// Takes the write lock of the database at `file`, logging into `folder`.
    static func take(_ file: URL, folder: URL) async throws -> DatabaseWriteLock {
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "sqlite3-lock", executable: URL(filePath: "/usr/bin/sqlite3"), arguments: [file.path(percentEncoded: false)],
                logFile: folder.appending(path: "sqlite3-lock.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        try process.send(line: "PRAGMA busy_timeout = 30000;")
        try process.send(line: "BEGIN IMMEDIATE;")
        try await eventually("sqlite3 holds the write lock", timeout: .seconds(30)) {
            try writeIsRefused(file)
        }
        return DatabaseWriteLock(process: process)
    }

    /// Whether a second `sqlite3`, waiting for no lock, is refused a write transaction on `file` (`sqlite3`'s output to
    /// a pipe is buffered, so the holder's own answer is not a signal); also how `QuietStop` sees that a frozen host
    /// holds the file's write lock.
    static func writeIsRefused(_ file: URL) throws -> Bool {
        let probe = Process()
        probe.executableURL = URL(filePath: "/usr/bin/sqlite3")
        probe.arguments = [file.path(percentEncoded: false), "PRAGMA busy_timeout = 0; BEGIN IMMEDIATE; ROLLBACK;"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        probe.waitUntilExit()
        return probe.terminationStatus != 0
    }

    /// The number of rows of `table` in the database at `file`, read by the system's `sqlite3` (only unsealed columns
    /// are touched).
    static func rowCount(of table: String, in file: URL) throws -> Int {
        let lines = try values(of: "SELECT COUNT(*) FROM \(table)", in: file)
        guard let last = lines.last, let count = Int(last) else {
            throw HarnessFailure.malformed(what: "sqlite3 count of \(table)", reason: lines.joined(separator: "\n"))
        }
        return count
    }

    /// The single-column rows `query` selects from the database at `file`, read by the system's `sqlite3` opened read-only,
    /// as text.
    static func values(of query: String, in file: URL) throws -> [String] {
        let probe = Process()
        probe.executableURL = URL(filePath: "/usr/bin/sqlite3")
        probe.arguments = ["-readonly", "-cmd", ".timeout 5000", file.path(percentEncoded: false), "\(query);"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// A lock over a started process.
    private init(process: ManagedProcess) {
        self.process = process
    }

    /// Rolls back and ends the process.
    func release() async {
        try? process.send(line: "ROLLBACK;")
        process.closeInput()
        if await process.waitForExit(timeout: .seconds(10)) == nil {
            process.send(.kill)
            _ = await process.waitForExit(timeout: .seconds(5))
        }
    }
}
